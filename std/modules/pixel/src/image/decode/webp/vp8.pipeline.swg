//! Format: WebP still-image decoder component.
//! Role: This file reconstructs the macroblock rows of a large lossy image beside the token parser.
//
#global namespace Webp
#global #[Swag.StrictSafety]

using Swag, Core

// Smaller pictures finish before a second worker repays its start.
private const PipelinePixels = 128 * 1024

// Rows that are parsed while the ones before them are reconstructed.
private const BatchRows = 8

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
    #[Swag.View]
    decoder: *Vp8Decoder
    #[Swag.View]
    result: *Image
    #[Swag.View]
    alpha:    [..] const u8
    factor:   s32     // Reduction of the picture for a preview.
    row:      s32
    storageY: s32     // Position of `row` in the window.
}

impl Vp8RowWriter
{
    private mtd writeRow(row, storageRow: s32)
    {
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
        if .storageY != WindowRows
        {
            return
        }

        // Keep the previous two rows contiguous for the next horizontal boundary filter.
        let decoder = .decoder
        keepLastRows(decoder.y.toSlice(), cast(u64, decoder.yStride) * 16)
        keepLastRows(decoder.cb.toSlice(), cast(u64, decoder.cStride) * 8)
        keepLastRows(decoder.cr.toSlice(), cast(u64, decoder.cStride) * 8)
        let params  = decoder.perMbFilterParams.toSlice()
        let mbWidth = cast(u64, decoder.mbWidth)
        Slice.copy(params[mbWidth until 2 * mbWidth], params[(WindowRows - 1) * mbWidth until WindowRows * mbWidth])
        .storageY = 2
    }

    private func keepLastRows(plane: [..] u8, size: u64)
    {
        Slice.copy(plane[0 until size * 2], plane[size * (WindowRows - 2) until size * WindowRows])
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

// Rows that are parsed, and that wait for their reconstruction.
private struct Vp8ParsedRows
{
    blocks: Array!{Vp8ParsedBlock}
    count:  s32     // Number of rows
}

private impl Vp8ParsedRows
{
    // Returns the blocks of the row `index`.
    mtd rowBlocks(index, mbWidth: s32)->[..] Vp8ParsedBlock
        where result from .blocks
    {
        let first = cast(u64, index) * cast(u64, mbWidth)
        return .blocks.toSlice()[first until first + cast(u64, mbWidth)]
    }

    // Parses the rows of the picture from `first`, as many as there is place for.
    mtd parse(decoder: *Vp8Decoder, first: s32)
    {
        .count = Math.min(BatchRows, decoder.mbHeight - first)
        for index in .count
        {
            let blocks = .rowBlocks(index, decoder.mbWidth)
            decoder.leftMb = {}
            for column in decoder.mbWidth
            {
                let block = ref blocks[column]
                block.noResidual = vp8ParseMacroblock(decoder, column, first + index)
                block.nzDcMask   = decoder.nzDcMask
                block.nzAcMask   = decoder.nzAcMask
                block.predY4     = decoder.predY4
                block.usePredY16 = decoder.usePredY16
                block.predY16    = decoder.predY16
                block.predC8     = decoder.predC8
                block.segment    = cast(u8, decoder.segment)
                if decoder.nzDcMask | decoder.nzAcMask
                {
                    Slice.copy(block.coeff[0 to], decoder.coeff[until 384])
                }
            }
        }
    }

    // Reconstructs the rows.
    mtd render(writer: *Vp8RowWriter)
    {
        let decoder = writer.decoder
        for index in .count
        {
            let blocks = .rowBlocks(index, decoder.mbWidth)
            writer.beginRow()
            for column in decoder.mbWidth
            {
                let block = ref blocks[column]
                decoder.nzDcMask   = block.nzDcMask
                decoder.nzAcMask   = block.nzAcMask
                decoder.predY4     = block.predY4
                decoder.usePredY16 = block.usePredY16
                decoder.predY16    = block.predY16
                decoder.predC8     = block.predC8
                decoder.segment    = block.segment
                if block.nzDcMask | block.nzAcMask
                {
                    Slice.copy(decoder.coeff[until 384], block.coeff[0 to])
                }

                vp8RenderMacroblock(decoder, column, writer.row, writer.storageY)
                vp8RecordFilter(decoder, column, writer.storageY, block.noResidual)
            }

            writer.endRow()
        }
    }
}

// Returns the decoder that reconstructs the picture of `decoder`.
//
// The two stages share nothing but the parsed rows, so each one has its own decoder.
private func painterOf(decoder: *const Vp8Decoder, windowRows: s32)->Vp8Decoder
    where result from nothing
{
    var result: #returntype
    result.header       = decoder.header
    result.mbWidth      = decoder.mbWidth
    result.mbHeight     = decoder.mbHeight
    result.filterHeader = decoder.filterHeader
    result.filterParams = decoder.filterParams
    result.planes.allocate(result.mbWidth, windowRows)
    return result
}

// Decodes every row of the picture. Returns before the checks of the partition ends.
func vp8DecodeRows(decoder: *Vp8Decoder, alpha: [..] const u8, result: *Image, factor: s32) fail
    where ends decoder.planes
    where lends decoder
    where waits
{
    let windowRows = Math.min(decoder.mbHeight, WindowRows)
    if Swag.workerCount() < 2 or cast(u64, decoder.header.width) * cast(u64, decoder.header.height) < PipelinePixels
    {
        decoder.planes.allocate(decoder.mbWidth, windowRows)
        var writer = Vp8RowWriter{decoder: decoder, result: result, alpha: alpha, factor: factor}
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

    var painter = painterOf(decoder, windowRows)

    // The next rows are parsed while the current ones are reconstructed.
    var writer = Vp8RowWriter{decoder: ref painter, result: result, alpha: alpha, factor: factor}
    var rows, nextRows: Vp8ParsedRows
    rows.blocks.resize(cast(u64, decoder.mbWidth) * BatchRows)
    nextRows.blocks.resize(cast(u64, decoder.mbWidth) * BatchRows)
    rows.parse(decoder, 0)
    var first = rows.count
    while rows.count != 0
    {
        var group: Swag.TaskGroup
        if first < decoder.mbHeight
        {
            let next = ref nextRows
            group.spawn(func|decoder, next, first|() { next.parse(decoder, first)
            })
        }

        rows.render(ref writer)
        group.wait()
        first += nextRows.count
        swap(ref rows, ref nextRows)
        nextRows.count = 0
    }

    try vp8CheckPartitions(decoder)
    writer.finish()
}
