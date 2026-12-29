//! Format: Panasonic RW2 raw format 7.
//! Role: Unpacks nine 14-bit CFA samples from each sixteen-byte block.

#global namespace Raw
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

internal struct PanasonicDecodeCancelledError
{
    using base: Swag.BaseError
}

#[Swag.Inline]
private func unpackPanasonic14(destination: [..] u16, packed: u64)
{
    const Mask = 0x3FFF_u64
    destination[0] = cast(u16, packed & Mask)
    destination[1] = cast(u16, (packed >> 14) & Mask)
    destination[2] = cast(u16, (packed >> 28) & Mask)
    destination[3] = cast(u16, (packed >> 42) & Mask)
}

#[Swag.Inline]
internal func readPanasonicC7Sample(bytes: [..] const u8, index: u64)->u32
{
    const WordOffset: [9] u8 = [0, 0, 0, 0, 7, 7, 7, 7, 8]
    const Shift:      [9] u8 = [0, 14, 28, 42, 0, 14, 28, 42, 48]
    let block  = index / 9
    let lane   = cast(u32, index - block * 9)
    let source = block * 16 + WordOffset[lane]
    let packed = Math.littleEndianToNative(Slice.loadAt!{u64}(bytes, source))
    return cast(u32, packed >> Shift[lane] & 0x3FFF)
}

#[Swag.Inline]
internal func readPanasonicC7Pair(bytes: [..] const u8, index: u64)->u32
{
    const Mask = 0x3FFF_u32
    let block  = index / 9
    let lane   = cast(u32, index - block * 9)
    let source = block * 16
    if lane == 8
    {
        let first  = cast(u32, Math.littleEndianToNative(Slice.loadAt!{u16}(bytes, source + 14))) & Mask
        let second = cast(u32, Math.littleEndianToNative(Slice.loadAt!{u16}(bytes, source + 16))) & Mask
        return first | (second << 14)
    }

    let bit    = lane * 14
    let offset = Math.min(bit >> 3, 8_u32)
    let packed = Math.littleEndianToNative(Slice.loadAt!{u64}(bytes, source + offset))
    return cast(u32, (packed >> (bit - offset * 8)) & 0x0FFF_FFFF)
}

internal func decodePanasonicC7(output: [..] u16, data: [..] const u8, width, height: u32) fail
{
    let blocks = width / 9
    let stride = cast(u64, blocks) * 16
    if not width or
       not height or
       width % 9 or
       output.count != cast(u64, width) * height or
       stride > data.count / height or
       stride * height != data.count
    {
        fail InvalidFormatError{"Panasonic C7 blocks do not cover the sensor"}
    }

    for y in height
    {
        if Swag.isCancelled()
        {
            fail PanasonicDecodeCancelledError{"Panasonic sensor decoding was cancelled"}
        }

        let input   = data[cast(u64, y) * stride until cast(u64, y + 1) * stride]
        let samples = output[cast(u64, y) * width until cast(u64, y + 1) * width]
        for block in blocks
        {
            let packed  = cast(u64, block) * 16
            let decoded = samples[cast(u64, block) * 9 until cast(u64, block + 1) * 9]
            unpackPanasonic14(decoded[until 4], Math.littleEndianToNative(Slice.loadAt!{u64}(input, packed)))
            unpackPanasonic14(decoded[4 until 8], Math.littleEndianToNative(Slice.loadAt!{u64}(input, packed + 7)))
            decoded[8] = Math.littleEndianToNative(Slice.loadAt!{u16}(input, packed + 14)) & 0x3FFF
        }
    }
}
