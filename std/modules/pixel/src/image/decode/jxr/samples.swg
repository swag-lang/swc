//! JPEG XR transform and overlap reconstruction over a bounded component grid.
#global #[Swag.StrictSafety]
#global namespace Jxr

using Swag, Core

internal struct ReconstructedPlane
{
    samples:       Array!{s64}
    lowpass:       Array!{s64}
    columns, rows: u32
    width, height: u64
}

internal func reconstructedPlane(stream: *const StreamHeader, plane: *const PlaneHeader, component: u64)->ReconstructedPlane
{
    var result: #returntype
    result.columns = blockColumns(plane.model, component)
    result.rows    = blockRows(plane.model, component)
    result.width   = cast(u64, stream.columns) * result.columns * 4
    result.height  = cast(u64, stream.rows) * result.rows * 4

    // Tile reconstruction initializes every block, with the grid bounded by reconstructFrame.
    discard result.samples.emplaceAddress(cast(u32, result.width * result.height))
    if stream.overlap == 2
    {
        discard result.lowpass.emplaceAddress(cast(u32, result.width * result.height / 16))
    }

    return result
}

internal impl ReconstructedPlane
{
    mtd takeSamples()->Array!{s64}
        where ends .samples
    {
        return #move .samples
    }

    mtd finish(stream: *const StreamHeader)
        where ends .lowpass
        where lends me
    {
        let width  = .width
        let height = .height
        if .lowpass.count
        {
            // The filtered values are of no use after this block.
            var lowpass = #move .lowpass
            let low     = lowpass.toSlice()
            if .columns == 2
            {
                filterPlane!{true}(low, stream, .columns, .rows)
            }
            else
            {
                filterPlane!{false}(low, stream, .columns, .rows)
            }

            inverseHighpass(.samples.toSlice()[until width * height], low, width, height)
        }

        if stream.overlap
        {
            filterPlane!{false}(.samples.toSlice(), stream, .columns * 4, .rows * 4)
        }
    }
}

// Where a tile writes the samples of a component, which has `columns` by `rows` blocks in a macroblock.
internal struct PlaneTile
{
    #[Swag.View]
    samples: Swag.Tile!{s64}
    #[Swag.View]
    lowpass:       Swag.Tile!{s64}     // Without a row when the frame has no second overlap stage
    columns, rows: u32
}

internal impl PlaneTile
{
    // Writes the macroblock at `left` and `top`, counted from the tile.
    mtd const write(left, top: u64, lows: *const ([16]s64), highs: *const ([16][16]s32), active: u32)
    {
        let columns = cast(u64, .columns)
        let rows    = cast(u64, .rows)
        let x       = left * columns
        let y       = top * rows
        let filter  = .lowpass.count() != 0
        for row in rows
        {
            let line  = (y + row) * 4
            let lines = [.samples[line], .samples[line + 1], .samples[line + 2], .samples[line + 3]]
            if not filter
            {
                writeBlockRow(ref lines, x * 4, row, columns, lows, highs, active)
                continue
            }

            Slice.copy(.lowpass[y + row][x until x + columns], (deref lows)[row * columns until (row + 1) * columns])
            for col in columns
            {
                let index = row * columns + col
                let at    = (x + col) * 4
                if not ((active >> index) & 1)
                {
                    // The remaining slots are initialized together by writeDcBlock.
                    lines[0][at] = 0
                    continue
                }

                let high = (deref highs)[index][0 to]
                for blockY in 4
                {
                    let target = lines[blockY][at until at + 4]
                    for blockX in 4
                    {
                        target[blockX] = high[blockY * 4 + blockX]
                    }
                }

                // This slot is replaced by the filtered lowpass value at projection.
                lines[0][at] = 1
            }
        }
    }
}

// Writes the row `row` of the blocks of a macroblock into the four `lines` of samples, from the sample `left`.
#[Swag.Inline]
private func writeBlockRow(lines: *const ([4] [..] s64), left, row, columns: u64, lows: *const ([16]s64), highs: *const ([16][16]s32), active: u32)
{
    for col in columns
    {
        let index = row * columns + col
        let at    = left + col * 4
        if not ((active >> index) & 1)
        {
            writeDcBlock(lines, at, (deref lows)[index])
            continue
        }

        var block: [16]s64
        let high = (deref highs)[index][0 to]
        for sample in 1 until 16
        {
            block[sample] = high[sample]
        }

        block[0] = (deref lows)[index]
        writeBlock(lines, at, ref block)
    }
}

// Writes a macroblock of 16 by 16 samples, one row after another.
#[Swag.Inline]
internal func writeSpatialMacroblock(target: *[256] s64, lows: *const ([16]s64), highs: *const ([16][16]s32), active: u32)
{
    let samples = (deref target)[0 to]
    for row in 4
    {
        let start = row * 64
        let lines = [samples[start until start + 16], samples[start + 16 until start + 32], samples[start + 32 until start + 48], samples[start + 48 until start + 64]]
        writeBlockRow(ref lines, 0, row, 4, lows, highs, active)
    }
}

// `samples` starts with the row `first` of blocks.
private func inverseHighpassRows(samples: [..] s64, lows: [..] const s64, width, first: u64)
{
    let columns = width / 4
    for row in samples.count / (width * 4)
    {
        let start = row * width * 4
        let lines = [samples[start until start + width], samples[start + width until start + 2 * width], samples[start + 2 * width until start + 3 * width], samples[start + 3 * width until start + 4 * width]]
        let low   = lows[(first + row) * columns until (first + row + 1) * columns]
        for col in columns
        {
            let at = col * 4
            let dc = low[col]
            if not lines[0][at]
            {
                writeDcBlock(ref lines, at, dc)
                continue
            }

            var block: [16]s64
            for line, blockY in lines
            {
                Slice.storeAt(block, blockY * 4, Slice.loadAt!{Math.Simd.S64x2}(line, at))
                Slice.storeAt(block, blockY * 4 + 2, Slice.loadAt!{Math.Simd.S64x2}(line, at + 2))
            }

            block[0] = dc
            writeBlock(ref lines, at, ref block)
        }
    }
}

private func inverseHighpass(samples: [..] s64, lows: [..] const s64, width, height: u64)
    where lends samples
    where lends lows
{
    let rows  = height / 4
    let lanes = Math.min(rows, Math.min(cast(u64, Swag.workerCount()) + 1, 4_u64))
    if lanes < 2 or width * height < 600_000
    {
        inverseHighpassRows(samples, lows, width, 0)
        return
    }

    var parts = Swag.lanesOf(samples, width * 4, lanes)
    let mine  = parts.take()
    var jobs: Swag.TaskGroup
    for lane in 1 until parts.count()
    {
        let part  = parts.take()
        let first = parts.firstRow(lane)
        jobs.spawn(func|part, lows, width, first|()
        {
            inverseHighpassRows(part, lows, width, first)
        })
    }

    inverseHighpassRows(mine, lows, width, 0)
}

#[Swag.Inline]
private func writeDcBlock(lines: *const ([4] [..] s64), at: u64, dc: s64)
{
    // The inverse lifting steps distribute the remainder according to the even groups.
    let first = dc >> 1
    let other = dc - first
    let a     = first >> 1
    let b     = other >> 1
    let c     = other - b
    let row0  = (deref lines)[0][at until at + 4]
    let row1  = (deref lines)[1][at until at + 4]
    let row2  = (deref lines)[2][at until at + 4]
    let row3  = (deref lines)[3][at until at + 4]
    row0[0] = first - a
    row0[1] = c
    row0[2] = b
    row0[3] = a
    row1[0] = c
    row1[1] = c
    row1[2] = b
    row1[3] = b
    row2[0] = b
    row2[1] = b
    row2[2] = b
    row2[3] = b
    row3[0] = a
    row3[1] = b
    row3[2] = b
    row3[3] = a
}

#[Swag.Inline]
private func writeBlock(lines: *const ([4] [..] s64), at: u64, coefficients: *const ([16]s64))
{
    let samples = inverse4x4(coefficients)
    for row in 4
    {
        let line = (deref lines)[row]
        Slice.storeAt(line, at, Slice.loadAt!{Math.Simd.S64x2}(samples, 4 * row))
        Slice.storeAt(line, at + 2, Slice.loadAt!{Math.Simd.S64x2}(samples, 4 * row + 2))
    }
}
