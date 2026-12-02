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
    mtd allocate(stream: const *StreamHeader, plane: const *PlaneHeader, component: u64)
    {
        .columns = blockColumns(plane.model, component)
        .rows    = blockRows(plane.model, component)
        .width   = cast(u64, stream.columns) * .columns * 4
        .height  = cast(u64, stream.rows) * .rows * 4
        .samples.resize(.width * .height)
        if stream.overlap == 2
        {
            .lowpass.resize(.width * .height / 16)
        }
    }

    mtd write(left, top: u64, lows: const *[16]s64, highs: const *[16][16]s32, withHigh: bool)
    {
        let width          = .width
        let columns        = cast(u64, .columns)
        let rows           = cast(u64, .rows)
        let x              = left * columns
        let y              = top * rows
        let samples        = .samples.storage()
        let deferTransform = .lowpass.count != 0
        if deferTransform
        {
            let lowWidth = width / 4
            let low      = .lowpass.storage() + y * lowWidth + x
            for row in rows
            {
                Memory.copy(low + row * lowWidth, lows[].buffer + row * columns, columns * #sizeof(s64))
            }

            if not withHigh
            {
                return
            }
        }

        let start = samples + (y * width + x) * 4
        for row in rows
        {
            for col in columns
            {
                let index = row * columns + col
                let dst   = start + (row * width + col) * 4
                let high  = &highs[][index]
                if deferTransform
                {
                    for blockY in 4
                    {
                        for blockX in 4
                        {
                            dst[blockY * width + blockX] = high[][blockY * 4 + blockX]
                        }
                    }
                }
                else
                {
                    var block: [16]s64
                    if withHigh
                    {
                        for sample in 1 until 16
                        {
                            block[sample] = high[][sample]
                        }
                    }

                    block[0] = lows[][index]
                    writeBlock(dst, width, &block)
                }
            }
        }
    }

    mtd finish(stream: const *StreamHeader)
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

            let samples  = .samples.storage()
            let lowWidth = width / 4
            for row in height / 4
            {
                let target = samples + row * width * 4
                for col in lowWidth
                {
                    let blockStart = target + col * 4
                    var block: [16]s64
                    for blockY in 4
                    {
                        Memory.copy(block.buffer + blockY * 4, blockStart + width * blockY, 4 * #sizeof(s64))
                    }

                    block[0] = low[row * lowWidth + col]
                    writeBlock(blockStart, width, &block)
                }
            }

            .lowpass.free()
        }

        if stream.overlap
        {
            filterPlane!{false}(.samples.toSlice(), stream, .columns * 4, .rows * 4)
        }
    }
}

#[Swag.Inline]
private func writeBlock(target: [*]s64, width: u64, coefficients: const *[16]s64)
{
    let samples = inverse4x4(coefficients)
    for row in 4
    {
        Memory.copy(target + width * row, samples.buffer + 4 * row, 4 * #sizeof(s64))
    }
}
