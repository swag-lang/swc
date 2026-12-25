//! JPEG XR transform and overlap reconstruction over a bounded component grid.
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
        let samples = .samples.storage()
        let start   = samples + (y * width + x) * 4
        if not .lowpass.count
        {
            writeSpatialMacroblock(start, width, columns, rows, lows, highs, active)
            return
        }

        let lowWidth = width / 4
        let low      = .lowpass.storage() + y * lowWidth + x
        for row in rows
        {
            Memory.copy(low + row * lowWidth, (deref lows).buffer + row * columns, columns * #sizeof(s64))
        }

        for row in rows
        {
            for col in columns
            {
                let index = row * columns + col
                let dst   = start + (row * width + col) * 4
                if not ((active >> index) & 1)
                {
                    // The remaining slots are initialized together by writeDcBlock.
                    dst[0] = 0
                    continue
                }

                let high = ref (deref highs)[index]
                for blockY in 4
                {
                    for blockX in 4
                    {
                        dst[blockY * width + blockX] = (deref high)[blockY * 4 + blockX]
                    }
                }

                // This slot is replaced by the filtered lowpass value at projection.
                dst[0] = 1
            }
        }
    }

    mtd finish(stream: *const StreamHeader)
        where ends .lowpass
    {
        let width  = .width
        let height = .height
        if .lowpass.count
        {
            let low = .lowpass.toSlice()
            if .columns == 2
            {
                filterPlane!{true}(low, stream, .columns, .rows)
            }
            else
            {
                filterPlane!{false}(low, stream, .columns, .rows)
            }

            inverseHighpass(.samples.toSlice()[until width * height], low.buffer, width, height)
            .lowpass.free()
        }

        if stream.overlap
        {
            filterPlane!{false}(.samples.toSlice(), stream, .columns * 4, .rows * 4)
        }
    }
}

#[Swag.Inline]
internal func writeSpatialMacroblock(start: [*]s64, width, columns, rows: u64, lows: *const ([16]s64), highs: *const ([16][16]s32), active: u32)
{
    for row in rows
    {
        for col in columns
        {
            let index  = row * columns + col
            let target = start + (row * width + col) * 4
            if not ((active >> index) & 1)
            {
                writeDcBlock(target, width, (deref lows)[index])
                continue
            }

            var block: [16]s64
            let high = ref (deref highs)[index]
            for sample in 1 until 16
            {
                block[sample] = (deref high)[sample]
            }

            block[0] = (deref lows)[index]
            writeBlock(target, width, ref block)
        }
    }
}

// `samples` starts with the row `first` of blocks.
private func inverseHighpassRows(samples: [..]s64, lows: [*] const s64, width, first: u64)
{
    let columns = width / 4
    for row in samples.count / (width * 4)
    {
        let target = samples.buffer + row * width * 4
        let low    = lows + (first + row) * columns
        for col in columns
        {
            let blockStart = target + col * 4
            let dc         = low[col]
            if not blockStart[0]
            {
                writeDcBlock(blockStart, width, dc)
                continue
            }

            var block: [16]s64
            for blockY in 4
            {
                Memory.copy(block.buffer + blockY * 4, blockStart + width * blockY, 4 * #sizeof(s64))
            }

            block[0] = dc
            writeBlock(blockStart, width, ref block)
        }
    }
}

private func inverseHighpass(samples: [..]s64, lows: [*] const s64, width, height: u64)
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
private func writeDcBlock(target: [*]s64, width: u64, dc: s64)
{
    // The inverse lifting steps distribute the remainder according to the even groups.
    let first = dc >> 1
    let other = dc - first
    let a     = first >> 1
    let b     = other >> 1
    let c     = other - b
    target[0]             = first - a
    target[1]             = c
    target[2]             = b
    target[3]             = a
    target[width]         = c
    target[width + 1]     = c
    target[width + 2]     = b
    target[width + 3]     = b
    target[2 * width]     = b
    target[2 * width + 1] = b
    target[2 * width + 2] = b
    target[2 * width + 3] = b
    target[3 * width]     = a
    target[3 * width + 1] = b
    target[3 * width + 2] = b
    target[3 * width + 3] = a
}

#[Swag.Inline]
private func writeBlock(target: [*]s64, width: u64, coefficients: *const ([16]s64))
{
    let samples = inverse4x4(coefficients)
    for row in 4
    {
        Memory.copy(target + width * row, samples.buffer + 4 * row, 4 * #sizeof(s64))
    }
}
