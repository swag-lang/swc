//! Format: WebP still-image decoder component.
//! Role: This file reconstructs the macroblock rows of a large lossy image beside the token parser.
//
#global namespace Webp

using Swag, Core

// Smaller pictures finish before a second worker repays its start.
private const PipelinePixels = 128 * 1024

// Parsed rows that can wait for their reconstruction.
private const PipelineRows = 4

// Reconstructed rows kept for prediction and for the delayed loop filter.
private const WindowRows = 8

// The parsed state that reconstructs one macroblock.
private struct Vp8ParsedBlock
{
    coeff:      [384] s16
    nzDcMask:   u32
    nzAcMask:   u32
    predY4:     [4][4] u8
    usePredY16: bool
    predY16:    u8
    predC8:     u8
    segment:    u8
    noResidual: bool
}

// Reconstructs, filters, and writes the rows of a picture in order.
struct Vp8RowWriter
{
    decoder:  *Vp8Decoder
    result:   *Image
    alpha:    [..] const u8
    factor:   s32     // Reduction of the picture for a preview.
    keepPlanes: bool  // Keep the full filtered picture for GPU color conversion.
    row:      s32
    storageY: s32     // Position of `row` in the window.
}

impl Vp8RowWriter
{
    private mtd writeRow(row, storageRow: s32)
    {
        if .keepPlanes
        {
            return
        }

        if .factor == 1
        {
            vp8WriteRgbaRow(.decoder, .alpha, .result, row, storageRow)
        }
        else
        {
            vp8WriteReducedRgbaRow(.decoder, .alpha, .result, row, storageRow, .factor)
        }
    }

    // Makes room in the window for the current row.
    mtd beginRow()
    {
        if .keepPlanes or .storageY != WindowRows
        {
            return
        }

        // Keep the previous two rows contiguous for the next horizontal boundary filter.
        let decoder   = .decoder
        let yRowBytes = cast(u64, decoder.yStride) * 16
        let cRowBytes = cast(u64, decoder.cStride) * 8
        Memory.copy(decoder.y.storage(), decoder.y.storage() + yRowBytes * (WindowRows - 2), yRowBytes * 2)
        Memory.copy(decoder.cb.storage(), decoder.cb.storage() + cRowBytes * (WindowRows - 2), cRowBytes * 2)
        Memory.copy(decoder.cr.storage(), decoder.cr.storage() + cRowBytes * (WindowRows - 2), cRowBytes * 2)
        let params = decoder.perMbFilterParams.storage()
        Memory.copy(params + decoder.mbWidth, params + (WindowRows - 1) * decoder.mbWidth, cast(u64, decoder.mbWidth) * #sizeof(Vp8FilterParam))
        .storageY = 2
    }

    // Filters the row above the current one, which still supplied unfiltered prediction samples.
    // Once that filter runs, the preceding row cannot change and can be written out.
    mtd endRow()
    {
        if .row >= 1
        {
            vp8ApplyFilter(.decoder, .storageY - 1)
        }

        if .row >= 2
        {
            .writeRow(.row - 2, .storageY - 2)
        }

        .row      += 1
        .storageY += 1
    }

    // Filters and writes the last rows.
    mtd finish()
    {
        vp8ApplyFilter(.decoder, .storageY - 1)
        let remaining = Math.min(.row, 2)
        for index in remaining
        {
            .writeRow(.row - remaining + index, .storageY - remaining + index)
        }
    }
}

// Rows pass from the parser to the reconstruction through a ring.
//
// The parser never waits for a worker that did not start. It reconstructs a row itself instead,
// so that decoders which occupy every worker still advance.
#[Swag.NoCopy]
private struct Vp8Pipeline
{
    writer:    Vp8RowWriter
    blocks:    Array!{Vp8ParsedBlock}
    mutex:     Mutex
    changed:   Condition
    parsed:    s32      // Completed rows of the parser.
    rendered:  s32      // Completed rows of the reconstruction.
    rendering: bool     // Whether a thread owns the writer.
}

private impl Vp8Pipeline
{
    mtd rowBlocks(row: s32)->[*] Vp8ParsedBlock
    {
        return .blocks.storage() + cast(u64, row % PipelineRows) * cast(u64, .writer.decoder.mbWidth)
    }

    mtd parseRow(decoder: *Vp8Decoder, row: s32)
    {
        let blocks = .rowBlocks(row)
        decoder.leftMb = {}
        for column in decoder.mbWidth
        {
            let block = blocks + column
            block.noResidual = vp8ParseMacroblock(decoder, column, row)
            block.nzDcMask   = decoder.nzDcMask
            block.nzAcMask   = decoder.nzAcMask
            block.predY4     = decoder.predY4
            block.usePredY16 = decoder.usePredY16
            block.predY16    = decoder.predY16
            block.predC8     = decoder.predC8
            block.segment    = cast(u8, decoder.segment)
            if decoder.nzDcMask | decoder.nzAcMask
            {
                Memory.copy(ref block.coeff[0], ref decoder.coeff[0], #sizeof(block.coeff))
            }
        }
    }

    // Reconstructs the oldest parsed row. The caller owns the writer.
    mtd renderRow()
    {
        let blocks  = .rowBlocks(.writer.row)
        let decoder = .writer.decoder
        .writer.beginRow()
        for column in decoder.mbWidth
        {
            let block = blocks + column
            decoder.nzDcMask   = block.nzDcMask
            decoder.nzAcMask   = block.nzAcMask
            decoder.predY4     = block.predY4
            decoder.usePredY16 = block.usePredY16
            decoder.predY16    = block.predY16
            decoder.predC8     = block.predC8
            decoder.segment    = block.segment
            if block.nzDcMask | block.nzAcMask
            {
                Memory.copy(ref decoder.coeff[0], ref block.coeff[0], #sizeof(block.coeff))
            }

            vp8RenderMacroblock(decoder, column, .writer.row, .writer.storageY)
            vp8RecordFilter(decoder, column, .writer.storageY, block.noResidual)
        }

        .writer.endRow()
    }

    // Reconstructs one row with the mutex released.
    mtd advance()
    {
        .rendering = true
        .mutex.unlock()
        .renderRow()
        .mutex.lock()
        .rendering = false
        .rendered  += 1
        .changed.wakeAll()
    }

    // Reconstructs the rows that remain, each one as soon as it is parsed.
    mtd renderRows()
    {
        .mutex.lock()
        defer .mutex.unlock()
        while .rendered < .writer.decoder.mbHeight
        {
            if .rendering or .rendered == .parsed
            {
                .changed.wait(ref .mutex)
                continue
            }

            .advance()
        }
    }

    mtd parseRows(decoder: *Vp8Decoder)
    {
        for row in decoder.mbHeight
        {
            .mutex.lock()
            while .parsed - .rendered == PipelineRows
            {
                if .rendering
                {
                    .changed.wait(ref .mutex)
                }
                else
                {
                    .advance()
                }
            }

            .mutex.unlock()
            .parseRow(decoder, row)
            .mutex.lock()
            .parsed += 1
            .changed.wakeAll()
            .mutex.unlock()
        }
    }
}

// Reconstructs and validates the picture. Keep the filtered planes for GPU color conversion.
func vp8DecodeRows(decoder: *Vp8Decoder, alpha: [..] const u8, result: *Image, factor: s32, keepPlanes = false) fail
    where ends decoder.planes
    where waits
{
    let windowRows = keepPlanes ? decoder.mbHeight : Math.min(decoder.mbHeight, WindowRows)
    if Swag.workerCount() < 2 or cast(u64, decoder.header.width) * cast(u64, decoder.header.height) < PipelinePixels
    {
        decoder.planes.allocate(decoder.mbWidth, windowRows)
        var writer = Vp8RowWriter{decoder: decoder, result: result, alpha: alpha, factor: factor, keepPlanes: keepPlanes}
        for row in decoder.mbHeight
        {
            writer.beginRow()
            vp8DecodeMacroblockRow!{false}(decoder, row, writer.storageY)
            writer.endRow()
        }

        try vp8CheckPartitions(decoder)
        writer.finish()
        return
    }

    decoder.upMb.resize(decoder.mbWidth)

    // The two stages share nothing but the ring, so each one has its own decoder.
    var painter: Vp8Decoder
    painter.header       = decoder.header
    painter.mbWidth      = decoder.mbWidth
    painter.mbHeight     = decoder.mbHeight
    painter.filterHeader = decoder.filterHeader
    painter.filterParams = decoder.filterParams
    painter.planes.allocate(painter.mbWidth, windowRows)

    var pipeline = Vp8Pipeline{writer: Vp8RowWriter{decoder: ref painter, result: result, alpha: alpha, factor: factor, keepPlanes: keepPlanes}}
    pipeline.blocks.resize(cast(u64, decoder.mbWidth) * PipelineRows)
    let shared = ref pipeline
    var group: Swag.TaskGroup
    group.spawn(func|shared|() { shared.renderRows() })
    pipeline.parseRows(decoder)
    pipeline.renderRows()
    group.wait()

    try vp8CheckPartitions(decoder)
    pipeline.writer.finish()
    if keepPlanes
    {
        swap(ref decoder.planes, ref painter.planes)
    }
}
