//! Role: Encodes reversible JPEG 2000 code blocks as complete EBCOT passes.

#global namespace Jp2Tier1
#global private

using Swag, Core

internal struct EncodedCodeBlock
{
    bytes: Array!{u8}
    planes, passes: u32
}

private struct WriteBlock
{
    flags:        [*] u16
    coefficients: [*] const u32
    width, height, stride: u32
    orientation:  Orientation
    coder:        MqEncoder
}

#[Swag.Inline]
private func magnitudeBit(value, mask: u32)->u32 => cast(u32, (value & mask) != 0)

private impl WriteBlock
{
    #[Swag.Inline]
    mtd setSignificant(flag: [*] u16, coefficient, row: u32)
    {
        let negative = coefficient >> 31
        let coding   = signCoding(flag[0])
        .coder.write(coding & 31, negative ^ (coding >> 5))
        updateSignificance(flag, negative, row, .stride, false)
    }

    mtd significancePass(mask: u32)
    {
        for strip in (.height + 3) / 4
        {
            let y       = strip * 4
            let rows    = Math.min(4, .height - y)
            let flags   = .flags + (strip + 1) * .stride + 4
            let samples = .coefficients + y * .width
            for x in .width
            {
                let column = flags + x * 4
                let group  = deref cast(*const u64, column)
                if not (group & GroupNeighbors) or ((group | (group >> 1)) & GroupSignificant) == GroupSignificant
                {
                    continue
                }

                for row in rows
                {
                    let flag  = column + row
                    let state = flag[0]
                    if (state & (Significant | Visited)) or not (state & Neighbors)
                    {
                        continue
                    }

                    let sample = samples[row * .width + x]
                    let bit    = magnitudeBit(sample, mask)
                    .coder.write(zeroCoding(.orientation, state), bit)
                    if bit
                    {
                        .setSignificant(flag, sample, cast(u32, row))
                    }

                    flag[0] |= Visited
                }
            }
        }
    }

    mtd refinementPass(mask: u32)
    {
        for strip in (.height + 3) / 4
        {
            let flags   = .flags + (strip + 1) * .stride + 4
            let samples = .coefficients + strip * 4 * .width
            for x in .width
            {
                let column  = flags + x * 4
                let group   = deref cast(*const u64, column)
                var pending = group & GroupSignificant & ~(group >> 1)
                while pending
                {
                    let row     = Math.trailingZeros(pending) / 16
                    let flag    = column + row
                    let state   = flag[0]
                    let context = state & Refined ? 16 : (state & Neighbors ? 15 : 14)
                    .coder.write(context, magnitudeBit(samples[row * .width + x], mask))
                    flag[0] |= Refined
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
            let flags   = .flags + (strip + 1) * .stride + 4
            let samples = .coefficients + y * .width
            for x in .width
            {
                let column = flags + x * 4
                let group  = deref cast(*const u64, column)
                if ((group | (group >> 1)) & GroupSignificant) == GroupSignificant
                {
                    deref cast(*u64, column) = group & ~GroupVisited
                    continue
                }

                var begin: u32
                if rows == 4 and not group
                {
                    while begin < 4 and not magnitudeBit(samples[begin * .width + x], mask)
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
                    .setSignificant(column + begin, samples[begin * .width + x], begin)
                    begin += 1
                }

                for row in begin until rows
                {
                    let flag  = column + row
                    let state = flag[0]
                    if not (state & (Significant | Visited))
                    {
                        let sample = samples[row * .width + x]
                        let bit    = magnitudeBit(sample, mask)
                        .coder.write(zeroCoding(.orientation, state), bit)
                        if bit
                        {
                            .setSignificant(flag, sample, cast(u32, row))
                        }
                    }

                    flag[0] &= ~Visited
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
        let source = coefficients.buffer + cast(u64, y) * pitch
        let target = packed.buffer + y * width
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
    var block = WriteBlock{flags: flags.buffer, coefficients: packed.buffer, width: width, height: height,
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
