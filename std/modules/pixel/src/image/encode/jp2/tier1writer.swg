//! Role: Encodes reversible JPEG 2000 code blocks as complete EBCOT passes.

#global namespace Jp2Tier1
#global #[Swag.StrictSafety]
#global private

using Swag, Core

internal struct EncodedCodeBlock
{
    bytes: Array!{u8}
    planes, passes: u32
}

private struct WriteBlock
{
    #[Swag.View]
    flags:        [..] u16
    #[Swag.View]
    coefficients: [..] const u32
    width, height, stride: u32
    orientation:  Orientation
    coder:        MqEncoder
}

#[Swag.Inline]
private func magnitudeBit(value, mask: u32)->u32 => cast(u32, (value & mask) != 0)

private impl WriteBlock
{
    #[Swag.Inline]
    mtd setSignificant(flag: u64, coefficient, row: u32)
    {
        let negative = coefficient >> 31
        let coding   = signCoding(.flags[flag])
        .coder.write(coding & 31, negative ^ (coding >> 5))
        updateSignificance(.flags, flag, negative, row, .stride, false)
    }

    mtd significancePass(mask: u32)
    {
        for strip in (.height + 3) / 4
        {
            let y       = strip * 4
            let rows    = Math.min(4, .height - y)
            let flags   = cast(u64, (strip + 1) * .stride + 4)
            let samples = cast(u64, y * .width)
            for x in .width
            {
                let column = flags + x * 4
                let group  = Slice.loadAt!{u64}(.flags, column)
                if not (group & GroupNeighbors) or ((group | (group >> 1)) & GroupSignificant) == GroupSignificant
                {
                    continue
                }

                for row in rows
                {
                    let flag  = column + row
                    let state = .flags[flag]
                    if (state & (Significant | Visited)) or not (state & Neighbors)
                    {
                        continue
                    }

                    let sample = .coefficients[samples + row * .width + x]
                    let bit    = magnitudeBit(sample, mask)
                    .coder.write(zeroCoding(.orientation, state), bit)
                    if bit
                    {
                        .setSignificant(flag, sample, cast(u32, row))
                    }

                    .flags[flag] |= Visited
                }
            }
        }
    }

    mtd refinementPass(mask: u32)
    {
        for strip in (.height + 3) / 4
        {
            let flags   = cast(u64, (strip + 1) * .stride + 4)
            let samples = cast(u64, strip * 4 * .width)
            for x in .width
            {
                let column  = flags + x * 4
                let group   = Slice.loadAt!{u64}(.flags, column)
                var pending = group & GroupSignificant & ~(group >> 1)
                while pending
                {
                    let row     = Math.trailingZeros(pending) / 16
                    let flag    = column + row
                    let state   = .flags[flag]
                    let context = state & Refined ? 16 : (state & Neighbors ? 15 : 14)
                    .coder.write(context, magnitudeBit(.coefficients[samples + row * .width + x], mask))
                    .flags[flag] |= Refined
                    pending &= pending - 1
                }
            }
        }
    }

    mtd cleanupPass(mask: u32)
    {
        for strip in (.height + 3) / 4
        {
            let y       = strip * 4
            let rows    = Math.min(4, .height - y)
            let flags   = cast(u64, (strip + 1) * .stride + 4)
            let samples = cast(u64, y * .width)
            for x in .width
            {
                let column = flags + x * 4
                let group  = Slice.loadAt!{u64}(.flags, column)
                if ((group | (group >> 1)) & GroupSignificant) == GroupSignificant
                {
                    Slice.storeAt(.flags, column, group & ~GroupVisited)
                    continue
                }

                var begin: u32
                if rows == 4 and not group
                {
                    while begin < 4 and not magnitudeBit(.coefficients[samples + begin * .width + x], mask)
                    {
                        begin += 1
                    }

                    .coder.write(RunContext, cast(u32, begin < 4))
                    if begin == 4
                    {
                        continue
                    }

                    .coder.write(Uniform, begin >> 1)
                    .coder.write(Uniform, begin & 1)
                    .setSignificant(column + begin, .coefficients[samples + begin * .width + x], begin)
                    begin += 1
                }

                for row in begin until rows
                {
                    let flag  = column + row
                    let state = .flags[flag]
                    if not (state & (Significant | Visited))
                    {
                        let sample = .coefficients[samples + row * .width + x]
                        let bit    = magnitudeBit(sample, mask)
                        .coder.write(zeroCoding(.orientation, state), bit)
                        if bit
                        {
                            .setSignificant(flag, sample, cast(u32, row))
                        }
                    }

                    .flags[flag] &= ~Visited
                }
            }
        }
    }
}

internal func encodeBlock(coefficients: [..] const s32, width, height: u32, orientation: Orientation, stride = 0_u32)->EncodedCodeBlock
{
    var result:       EncodedCodeBlock
    var packed:       [4096] u32
    var maxMagnitude: u32
    let pitch = stride ? stride : width
    for y in height
    {
        let source = coefficients[cast(u64, y) * pitch until cast(u64, y) * pitch + width]
        let target = packed[y * width until y * width + width]
        for x in width
        {
            let value     = source[x]
            let magnitude = cast(u32, Math.abs(value))
            target[x]    = magnitude | (cast(u32, value < 0) << 31)
            maxMagnitude = Math.max(maxMagnitude, magnitude)
        }
    }

    if not maxMagnitude
    {
        return #move result
    }

    result.planes = 32 - Math.leadingZeros(maxMagnitude)
    result.passes = 3 * result.planes - 2
    var flags: [MaxFlags] u16
    var block = WriteBlock{flags: flags, coefficients: packed, width: width, height: height,
                           stride: (width + 2) * 4, orientation: orientation}
    block.coder.start()
    var mask = 1_u32 << (result.planes - 1)
    block.cleanupPass(mask)
    while mask > 1
    {
        mask >>= 1
        block.significancePass(mask)
        block.refinementPass(mask)
        block.cleanupPass(mask)
    }

    result.bytes = block.coder.finish()
    return #move result
}
