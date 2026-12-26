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

internal impl ReconstructedPlane
{
    mtd allocate(stream: *const StreamHeader, plane: *const PlaneHeader, component: u64)
        where ends .lowpass
        where ends .samples
    {
        .columns = blockColumns(plane.model, component)
        .rows    = blockRows(plane.model, component)
        .width   = cast(u64, stream.columns) * .columns * 4
        .height  = cast(u64, stream.rows) * .rows * 4

        // Tile reconstruction initializes every block, with the grid bounded by reconstructFrame.
        discard .samples.emplaceAddress(cast(u32, .width * .height))
        if stream.overlap == 2
        {
            discard .lowpass.emplaceAddress(cast(u32, .width * .height / 16))
        }
    }

    mtd write(left, top: u64, lows: *const ([16]s64), highs: *const ([16][16]s32), active: u32)
    {
        let width   = .width
        let columns = cast(u64, .columns)
        let rows    = cast(u64, .rows)
        let x       = left * columns
        let y       = top * rows
        let start   = .samples.toSlice()[(y * width + x) * 4 to]
        if not .lowpass.count
        {
            writeSpatialMacroblock(start, width, columns, rows, lows, highs, active)
            return
        }

        let lowWidth = width / 4
        let low      = .lowpass.toSlice()[y * lowWidth + x to]
        for row in rows
        {
            Slice.copy(low[row * lowWidth until row * lowWidth + columns], (deref lows)[row * columns until (row + 1) * columns])
        }

        for row in rows
        {
            for col in columns
            {
                let index = row * columns + col
                let dst   = start[(row * width + col) * 4 until (row * width + col) * 4 + 3 * width + 4]
                if not ((active >> index) & 1)
                {
                    // The remaining slots are initialized together by writeDcBlock.
                    dst[0] = 0
                    continue
                }

                let high = (deref highs)[index][0 to]
                for blockY in 4
                {
                    for blockX in 4
                    {
                        dst[blockY * width + blockX] = high[blockY * 4 + blockX]
                    }
                }

                // This slot is replaced by the filtered lowpass value at projection.
                dst[0] = 1
            }
        }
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

#[Swag.Inline]
internal func writeSpatialMacroblock(start: [..] s64, width, columns, rows: u64, lows: *const ([16]s64), highs: *const ([16][16]s32), active: u32)
{
    for row in rows
    {
        for col in columns
        {
            let index  = row * columns + col
            let target = start[(row * width + col) * 4 until (row * width + col) * 4 + 3 * width + 4]
            if not ((active >> index) & 1)
            {
                writeDcBlock(target, width, (deref lows)[index])
                continue
            }

            var block: [16]s64
            let high = (deref highs)[index][0 to]
            for sample in 1 until 16
            {
                block[sample] = high[sample]
            }

            block[0] = (deref lows)[index]
            writeBlock(target, width, ref block)
        }
    }
}

// `samples` starts with the row `first` of blocks.
private func inverseHighpassRows(samples: [..] s64, lows: [..] const s64, width, first: u64)
{
    let columns = width / 4
    for row in samples.count / (width * 4)
    {
        let target = samples[row * width * 4 until (row + 1) * width * 4]
        let low    = lows[(first + row) * columns until (first + row + 1) * columns]
        for col in columns
        {
            let blockStart = target[col * 4 until col * 4 + 3 * width + 4]
            let dc         = low[col]
            if not blockStart[0]
            {
                writeDcBlock(blockStart, width, dc)
                continue
            }

            var block: [16]s64
            for blockY in 4
            {
                Slice.storeAt(block, blockY * 4, Slice.loadAt!{Math.Simd.S64x2}(blockStart, width * blockY))
                Slice.storeAt(block, blockY * 4 + 2, Slice.loadAt!{Math.Simd.S64x2}(blockStart, width * blockY + 2))
            }

            block[0] = dc
            writeBlock(blockStart, width, ref block)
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
private func writeDcBlock(target: [..] s64, width: u64, dc: s64)
{
    // The inverse lifting steps distribute the remainder according to the even groups.
    let first = dc >> 1
    let other = dc - first
    let a     = first >> 1
    let b     = other >> 1
    let c     = other - b
    let row0  = target[0 until 4]
    let row1  = target[width until width + 4]
    let row2  = target[2 * width until 2 * width + 4]
    let row3  = target[3 * width until 3 * width + 4]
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
private func writeBlock(target: [..] s64, width: u64, coefficients: *const ([16]s64))
{
    let samples = inverse4x4(coefficients)
    for row in 4
    {
        Slice.storeAt(target, width * row, Slice.loadAt!{Math.Simd.S64x2}(samples, 4 * row))
        Slice.storeAt(target, width * row + 2, Slice.loadAt!{Math.Simd.S64x2}(samples, 4 * row + 2))
    }
}
