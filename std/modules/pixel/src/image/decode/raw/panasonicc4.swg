//! Format: 12-bit Panasonic RW2 raw format 4.
//! Role: Expands two-phase prediction in fourteen-sample blocks.

#global namespace Raw
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

internal const PanasonicC4Page = 0x4000_u64

private struct PanasonicC4Bits
{
    high, low: u64
}

private impl PanasonicC4Bits
{
    #[Swag.Inline]
    mtd read(count: u32)->u32
    {
        let value = .high >> (64 - count)
        .high = (.high << #wrap count) | (.low >> (64 - count))
        .low  <<= #wrap count
        return cast(u32, value)
    }
}

#[Swag.Inline]
private func adjustPanasonicC4(prediction: s32, code, shift: u32)->s32
{
    let distance = prediction - (0x80_s32 << shift)
    let base     = distance >= 0 and shift != 4 ? distance : prediction & ((1_s32 << shift) - 1)
    return code ? base + cast(s32, code << shift) : prediction
}

#[Swag.Inline]
private func decodePanasonicC4Initialized(target: [..] u16, high, low: u64, first, second: s32)
{
    const Mask = 0x03FF_FFFF_u64
    let codes = [(high >> 14) & Mask, ((high << #wrap 12) | (low >> 52)) & Mask, (low >> 26) & Mask, low & Mask]
    target[0] = cast(u16, first)
    target[1] = cast(u16, second)
    var next  = first
    var other = second
    for group in 4_u32
    {
        let encoded = cast(u32, codes[group])
        let shift   = 4 >> (3 - (encoded >> 24))
        let a       = adjustPanasonicC4(next, (encoded >> 16) & 255, shift)
        let b       = adjustPanasonicC4(other, (encoded >> 8) & 255, shift)
        let c       = adjustPanasonicC4(a, encoded & 255, shift)
        target[2 + 3 * group] = cast(u16, a)
        target[3 + 3 * group] = cast(u16, b)
        target[4 + 3 * group] = cast(u16, c)
        next                  = b
        other                 = c
    }
}

#[Swag.Inline]
private func decodePanasonicC4Block(target: [..] u16, high, low: u64)
{
    let first  = cast(s32, high >> 52)
    let second = cast(s32, (high >> 40) & 4095)
    if first >= 16 and second >= 16
    {
        decodePanasonicC4Initialized(target, high, low, first, second)
        return
    }

    var bits = PanasonicC4Bits{high, low}
    var predict: [2] s32
    var initialized, shift: u32
    for index in 14_u32
    {
        if index % 3 == 2
        {
            shift = 4 >> (3 - bits.read(2))
        }

        let phase = index & 1
        let code  = bits.read(8)
        var value = predict[phase]
        if initialized & (1 << phase)
        {
            if code
            {
                value -= 0x80_s32 << shift
                if value < 0 or shift == 4
                {
                    value &= (1_s32 << shift) - 1
                }

                value += cast(s32, code << shift)
            }
        }
        else if code or index >= 12
        {
            value       = cast(s32, (code << 4) | bits.read(4))
            initialized |= 1 << phase
        }

        // Preserve the reconstructed border samples along with the active mosaic.
        predict[phase] = value
        target[index]  = cast(u16, value)
    }
}

#[Swag.Inline]
internal func readPanasonicC4Block(source: [..] const u8, position: u64, output: [..] u16)
{
    const PageMask = PanasonicC4Page - 1
    let page = position & ~PageMask

    // Every page begins at byte 0x2008 of the logical block order.
    let byte = (position + 0x1FF8_u64) & PageMask
    let low  = Math.littleEndianToNative(Slice.loadAt!{u64}(source, page + byte))
    let high = Math.littleEndianToNative(Slice.loadAt!{u64}(source, page + ((byte + 8) & PageMask)))
    decodePanasonicC4Block(output, high, low)
}

internal func decodePanasonicC4(output: [..] u16, source: [..] const u8, width, height: u32, decodedRows: [..] const bool = []) fail
{
    let columns  = width / 14
    let rowBytes = cast(u64, columns) * 16
    const PageMask = PanasonicC4Page - 1
    if not width or
       not height or
       width % 14 or
       source.count & PageMask or
       rowBytes > source.count / height or
       source.count - rowBytes * height > PageMask or
       output.count != cast(u64, width) * height or
       (decodedRows.count and decodedRows.count != height)
    {
        fail InvalidFormatError{"Panasonic C4 blocks do not cover the sensor"}
    }

    var position = 0_u64
    for y in height
    {
        if Swag.isCancelled()
        {
            fail PanasonicDecodeCancelledError{"Panasonic sensor decoding was cancelled"}
        }

        if decodedRows.count and decodedRows[y]
        {
            position += rowBytes
            continue
        }

        let samples = output[cast(u64, y) * width until cast(u64, y + 1) * width]
        for block in columns
        {
            readPanasonicC4Block(source, position, samples[cast(u64, block) * 14 until cast(u64, block + 1) * 14])
            position += 16
        }
    }
}
