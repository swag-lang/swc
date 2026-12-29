//! Format: 12-bit Panasonic RW2 raw format 6.
//! Role: Expands predictive samples in each sixteen-byte block.

#global namespace Raw
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

#[Swag.Inline]
private func panasonicC6Sample(value: u32)->u16
{
    // The compressed predictors include a bias of fifteen codes.
    return value > 15 ? cast(u16, value - 15) : 0
}

#[Swag.Inline]
private func decodePanasonicC6Initialized(output: [..] u16, groups: [4] u64, first, second: u32)
{
    var next  = first
    var other = second
    for group in 4_u32
    {
        let encoded = cast(u32, groups[group])
        let scale   = encoded >> 24
        let shift   = scale == 3 ? 4_u32 : scale
        let bias    = shift == 4 ? Swag.U32.Max : 0x80_u32 << shift
        let a       = (((encoded >> 16) & 255) << shift) + (Math.max(next, bias) - bias)
        let b       = (((encoded >> 8) & 255) << shift) + (Math.max(other, bias) - bias)
        let c       = ((encoded & 255) << shift) + (Math.max(a, bias) - bias)
        let index   = 2 + group * 3
        output[index]     = panasonicC6Sample(a)
        output[index + 1] = panasonicC6Sample(b)
        output[index + 2] = panasonicC6Sample(c)
        next              = b
        other             = c
    }
}

#[Swag.Inline]
private func decodePanasonicC6Block(output: [..] u16, high, low: u64)
{
    const GroupMask = 0x03FF_FFFF_u64
    let groups = [(high >> 14) & GroupMask, ((high << #wrap 12) | low >> 52) & GroupMask, (low >> 26) & GroupMask, low & GroupMask]
    let first  = cast(u32, high >> 52)
    let second = cast(u32, (high >> 40) & 4095)
    output[0] = panasonicC6Sample(first)
    output[1] = panasonicC6Sample(second)
    if first and second
    {
        decodePanasonicC6Initialized(output, groups, first, second)
        return
    }

    var previous    = [first, second]
    var initialized = (first ? 1_u32 : 0) | (second ? 2_u32 : 0)

    for group in 4_u32
    {
        let encoded = cast(u32, groups[group])
        let scale   = encoded >> 24
        let shift   = scale == 3 ? 4_u32 : scale
        let bias    = 0x80_u32 << shift
        for member in 3_u32
        {
            let index = 2 + group * 3 + member
            let phase = index & 1
            let code  = (encoded >> ((2 - member) * 8)) & 255
            var value = code
            if initialized & (1 << phase)
            {
                value <<= #wrap shift
                if shift < 4 and previous[phase] > bias
                {
                    value += previous[phase] - bias
                }
            }
            else if code
            {
                initialized |= 1 << phase
            }

            previous[phase] = value
            output[index]   = panasonicC6Sample(value)
        }
    }
}

#[Swag.Inline]
internal func readPanasonicC6Block(source: [..] const u8, position: u64, output: [..] u16)
{
    let low  = Math.littleEndianToNative(Slice.loadAt!{u64}(source, position))
    let high = Math.littleEndianToNative(Slice.loadAt!{u64}(source, position + 8))
    decodePanasonicC6Block(output, high, low)
}

internal func decodePanasonicC6(output: [..] u16, data: [..] const u8, width, height: u32, decodedRows: [..] const bool = []) fail
{
    let blocks = width / 14
    let stride = cast(u64, blocks) * 16
    if not width or
       not height or
       width % 14 or
       output.count != cast(u64, width) * height or
       (decodedRows.count and decodedRows.count != height) or
       stride > data.count / height or
       stride * height != data.count
    {
        fail InvalidFormatError{"Panasonic C6 blocks do not cover the sensor"}
    }

    for y in height
    {
        if Swag.isCancelled()
        {
            fail PanasonicDecodeCancelledError{"Panasonic sensor decoding was cancelled"}
        }

        if decodedRows.count and decodedRows[y]
        {
            continue
        }

        let input  = cast(u64, y) * stride
        let target = output[cast(u64, y) * width until cast(u64, y + 1) * width]
        for block in blocks
        {
            readPanasonicC6Block(data, input + cast(u64, block) * 16, target[cast(u64, block) * 14 until cast(u64, block + 1) * 14])
        }
    }
}
