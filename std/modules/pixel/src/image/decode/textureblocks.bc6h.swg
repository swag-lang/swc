#global #[Swag.StrictSafety]

//! Format: BC6H signed and unsigned HDR blocks in DDS and KTX2.
//! Supported: All fourteen endpoint layouts, with packed RGBF16 output.
//! Role: Reconstructs the two or four endpoints and interpolates the 4 × 4 block.
//
// @LICENCE: MIT
// @ORIGIN: BC6H endpoint field order from bcdec, https://github.com/iOrange/bcdec
// @MODIFIED: Packed the endpoint field layouts for the Swag decoder.
// @NOTICE: /THIRDPARTY.md#bcdec

#global namespace TextureBlocks

using Core, Core.Math

private enum Bc6hChannel
{
    R0
    G0
    B0
    R1
    G1
    B1
    R2
    G2
    B2
    R3
    G3
    B3
}

private struct Bc6hField
{
    channel: Bc6hChannel
    bits:    s8     // Negative widths read the field's most significant bit first.
    shift:   u8
}

private struct Bc6hMode
{
    firstField:  u32
    fieldCount:  u32
    baseBits:    u32
    channelBits: [3] u32
    transformed: bool
}

// Listed in stream order after the mode prefix. Each field fills contiguous bits
// of an endpoint component. The partition and texel indices follow these fields.
private const Bc6hFields: [236] Bc6hField = [
    // Prefix 00.
    {.G2, 1, 4}, {.B2, 1, 4}, {.B3, 1, 4}, {.R0, 10, 0},
    {.G0, 10, 0}, {.B0, 10, 0}, {.R1, 5, 0}, {.G3, 1, 4},
    {.G2, 4, 0}, {.G1, 5, 0}, {.B3, 1, 0}, {.G3, 4, 0},
    {.B1, 5, 0}, {.B3, 1, 1}, {.B2, 4, 0}, {.R2, 5, 0},
    {.B3, 1, 2}, {.R3, 5, 0}, {.B3, 1, 3},
    // Prefix 01.
    {.G2, 1, 5}, {.G3, 1, 4}, {.G3, 1, 5}, {.R0, 7, 0},
    {.B3, 1, 0}, {.B3, 1, 1}, {.B2, 1, 4}, {.G0, 7, 0},
    {.B2, 1, 5}, {.B3, 1, 2}, {.G2, 1, 4}, {.B0, 7, 0},
    {.B3, 1, 3}, {.B3, 1, 5}, {.B3, 1, 4}, {.R1, 6, 0},
    {.G2, 4, 0}, {.G1, 6, 0}, {.G3, 4, 0}, {.B1, 6, 0},
    {.B2, 4, 0}, {.R2, 6, 0}, {.R3, 6, 0},
    // Prefix 00010.
    {.R0, 10, 0}, {.G0, 10, 0}, {.B0, 10, 0}, {.R1, 5, 0},
    {.R0, 1, 10}, {.G2, 4, 0}, {.G1, 4, 0}, {.G0, 1, 10},
    {.B3, 1, 0}, {.G3, 4, 0}, {.B1, 4, 0}, {.B0, 1, 10},
    {.B3, 1, 1}, {.B2, 4, 0}, {.R2, 5, 0}, {.B3, 1, 2},
    {.R3, 5, 0}, {.B3, 1, 3},
    // Prefix 00110.
    {.R0, 10, 0}, {.G0, 10, 0}, {.B0, 10, 0}, {.R1, 4, 0},
    {.R0, 1, 10}, {.G3, 1, 4}, {.G2, 4, 0}, {.G1, 5, 0},
    {.G0, 1, 10}, {.G3, 4, 0}, {.B1, 4, 0}, {.B0, 1, 10},
    {.B3, 1, 1}, {.B2, 4, 0}, {.R2, 4, 0}, {.B3, 1, 0},
    {.B3, 1, 2}, {.R3, 4, 0}, {.G2, 1, 4}, {.B3, 1, 3},
    // Prefix 01010.
    {.R0, 10, 0}, {.G0, 10, 0}, {.B0, 10, 0}, {.R1, 4, 0},
    {.R0, 1, 10}, {.B2, 1, 4}, {.G2, 4, 0}, {.G1, 4, 0},
    {.G0, 1, 10}, {.B3, 1, 0}, {.G3, 4, 0}, {.B1, 5, 0},
    {.B0, 1, 10}, {.B2, 4, 0}, {.R2, 4, 0}, {.B3, 1, 1},
    {.B3, 1, 2}, {.R3, 4, 0}, {.B3, 1, 4}, {.B3, 1, 3},
    // Prefix 01110.
    {.R0, 9, 0}, {.B2, 1, 4}, {.G0, 9, 0}, {.G2, 1, 4},
    {.B0, 9, 0}, {.B3, 1, 4}, {.R1, 5, 0}, {.G3, 1, 4},
    {.G2, 4, 0}, {.G1, 5, 0}, {.B3, 1, 0}, {.G3, 4, 0},
    {.B1, 5, 0}, {.B3, 1, 1}, {.B2, 4, 0}, {.R2, 5, 0},
    {.B3, 1, 2}, {.R3, 5, 0}, {.B3, 1, 3},
    // Prefix 10010.
    {.R0, 8, 0}, {.G3, 1, 4}, {.B2, 1, 4}, {.G0, 8, 0},
    {.B3, 1, 2}, {.G2, 1, 4}, {.B0, 8, 0}, {.B3, 1, 3},
    {.B3, 1, 4}, {.R1, 6, 0}, {.G2, 4, 0}, {.G1, 5, 0},
    {.B3, 1, 0}, {.G3, 4, 0}, {.B1, 5, 0}, {.B3, 1, 1},
    {.B2, 4, 0}, {.R2, 6, 0}, {.R3, 6, 0},
    // Prefix 10110.
    {.R0, 8, 0}, {.B3, 1, 0}, {.B2, 1, 4}, {.G0, 8, 0},
    {.G2, 1, 5}, {.G2, 1, 4}, {.B0, 8, 0}, {.G3, 1, 5},
    {.B3, 1, 4}, {.R1, 5, 0}, {.G3, 1, 4}, {.G2, 4, 0},
    {.G1, 6, 0}, {.G3, 4, 0}, {.B1, 5, 0}, {.B3, 1, 1},
    {.B2, 4, 0}, {.R2, 5, 0}, {.B3, 1, 2}, {.R3, 5, 0},
    {.B3, 1, 3},
    // Prefix 11010.
    {.R0, 8, 0}, {.B3, 1, 1}, {.B2, 1, 4}, {.G0, 8, 0},
    {.B2, 1, 5}, {.G2, 1, 4}, {.B0, 8, 0}, {.B3, 1, 5},
    {.B3, 1, 4}, {.R1, 5, 0}, {.G3, 1, 4}, {.G2, 4, 0},
    {.G1, 5, 0}, {.B3, 1, 0}, {.G3, 4, 0}, {.B1, 6, 0},
    {.B2, 4, 0}, {.R2, 5, 0}, {.B3, 1, 2}, {.R3, 5, 0},
    {.B3, 1, 3},
    // Prefix 11110.
    {.R0, 6, 0}, {.G3, 1, 4}, {.B3, 1, 0}, {.B3, 1, 1},
    {.B2, 1, 4}, {.G0, 6, 0}, {.G2, 1, 5}, {.B2, 1, 5},
    {.B3, 1, 2}, {.G2, 1, 4}, {.B0, 6, 0}, {.G3, 1, 5},
    {.B3, 1, 3}, {.B3, 1, 5}, {.B3, 1, 4}, {.R1, 6, 0},
    {.G2, 4, 0}, {.G1, 6, 0}, {.G3, 4, 0}, {.B1, 6, 0},
    {.B2, 4, 0}, {.R2, 6, 0}, {.R3, 6, 0},
    // Prefix 00011.
    {.R0, 10, 0}, {.G0, 10, 0}, {.B0, 10, 0}, {.R1, 10, 0},
    {.G1, 10, 0}, {.B1, 10, 0},
    // Prefix 00111.
    {.R0, 10, 0}, {.G0, 10, 0}, {.B0, 10, 0}, {.R1, 9, 0},
    {.R0, 1, 10}, {.G1, 9, 0}, {.G0, 1, 10}, {.B1, 9, 0},
    {.B0, 1, 10},
    // Prefix 01011.
    {.R0, 10, 0}, {.G0, 10, 0}, {.B0, 10, 0}, {.R1, 8, 0},
    {.R0, -2, 10}, {.G1, 8, 0}, {.G0, -2, 10}, {.B1, 8, 0},
    {.B0, -2, 10},
    // Prefix 01111.
    {.R0, 10, 0}, {.G0, 10, 0}, {.B0, 10, 0}, {.R1, 4, 0},
    {.R0, -6, 10}, {.G1, 4, 0}, {.G0, -6, 10}, {.B1, 4, 0},
    {.B0, -6, 10}]

private const Bc6hModes: [14] Bc6hMode = [
    {0,   19, 10, [5, 5, 5],    true},
    {19,  23, 7,  [6, 6, 6],    true},
    {42,  18, 11, [5, 4, 4],    true},
    {60,  20, 11, [4, 5, 4],    true},
    {80,  20, 11, [4, 4, 5],    true},
    {100, 19, 9,  [5, 5, 5],    true},
    {119, 19, 8,  [6, 5, 5],    true},
    {138, 21, 8,  [5, 6, 5],    true},
    {159, 21, 8,  [5, 5, 6],    true},
    {180, 23, 6,  [6, 6, 6],    false},
    {203, 6,  10, [10, 10, 10], false},
    {209, 9,  11, [9, 9, 9],    true},
    {218, 9,  12, [8, 8, 8],    true},
    {227, 9,  16, [4, 4, 4],    true}]

private const Bc6hModeIndex: [32] u32 = [
    0, 1, 2, 10, 0, 1, 3, 11,
    0, 1, 4, 12, 0, 1, 5, 13,
    0, 1, 6, 255, 0, 1, 7, 255,
    0, 1, 8, 255, 0, 1, 9, 255]

#[Swag.ConstExpr]
private func packBc6hFields()->[236, 3] s32
{
    var packed: #returntype
    for field, index in Bc6hFields
    {
        packed[index, 0] = cast(s32, field.channel)
        packed[index, 1] = field.bits
        packed[index, 2] = field.shift
    }

    return packed
}

#[Swag.ConstExpr]
private func packBc6hModes()->[14, 7] u32
{
    var packed: #returntype
    for mode, index in Bc6hModes
    {
        packed[index, 0] = mode.firstField
        packed[index, 1] = mode.fieldCount
        packed[index, 2] = mode.baseBits
        packed[index, 3] = mode.channelBits[0]
        packed[index, 4] = mode.channelBits[1]
        packed[index, 5] = mode.channelBits[2]
        packed[index, 6] = cast(u32, mode.transformed)
    }

    return packed
}

private const Bc6hFieldWords = packBc6hFields()
private const Bc6hModeWords = packBc6hModes()

#[Swag.Inline]
private func bc6hMode(index: u32)->Bc6hMode =>
    {Bc6hModeWords[index, 0], Bc6hModeWords[index, 1], Bc6hModeWords[index, 2],
     [Bc6hModeWords[index, 3], Bc6hModeWords[index, 4], Bc6hModeWords[index, 5]], Bc6hModeWords[index, 6] != 0}

#[Swag.Inline]
private func extendBc6hSign(value: s32, width: u32)->s32
{
    let sign = 1_s32 << (width - 1)
    return (value ^ sign) - sign
}

private func expandBc6hEndpoint!{Signed: bool}(value: s32, width: u32)->s32
{
    #static if Signed
    {
        if width == 16 or value == 0
        {
            return value
        }

        let magnitude = Math.abs(value)
        let limit     = (1_s32 << (width - 1)) - 1
        let expanded  = magnitude >= limit ? 0x7FFF : ((magnitude << 15) + 0x4000) >> (width - 1)
        return value < 0 ? -expanded : expanded
    }
    else
    {
        if width >= 15 or value == 0
        {
            return value
        }

        return value == (1_s32 << width) - 1 ? 0xFFFF : ((value << 16) + 0x8000) >> width
    }
}

#[Swag.Inline]
private func encodeBc6hHalf!{Signed: bool}(value: s32)->u32
{
    #static if Signed
    {
        let magnitude = (Math.abs(value) * 31) >> 5
        let sign      = value < 0 and magnitude != 0 ? 0x8000 : 0
        return cast(u32, sign | magnitude)
    }
    else
    {
        return cast(u32, (value * 31) >> 6)
    }
}

#[Swag.Inline]
private func readBc6hField!{Reader}(bits: *Reader, width: s32)->s32
{
    if width >= 0
    {
        return cast(s32, bits.read(cast(u32, width)))
    }

    let count = cast(u32, -width)
    return cast(s32, Math.reverse(bits.read(count)) >> (32 - count))
}

#[Swag.NoInline]
internal func decodeBc6hBlock!{Signed: bool}(source: [..] const u8, output: *[16, 3] u16)
{
    var bits = BlockBits{loadAlphaBits(source), loadAlphaBits(source[8 to])}
    decodeBc6hColors!{Signed, BlockBits, u16}(ref bits, cast(u32, source[0] & 31), output)
}

func decodeBc6hColors!{Signed: bool, Reader, Word}(bits: *Reader, prefix: u32, output: *[16, 3] Word)
{
    let index = Bc6hModeIndex[prefix]
    if index == 255
    {
        // Reserved modes decode to black.
        for pixel in 16_u32
        {
            for channel in 3_u32
            {
                (deref output)[pixel, channel] = 0
            }
        }

        return
    }

    discard bits.read((prefix & 3) <= 1 ? 2 : 5)
    let mode = bc6hMode(index)
    var components: [12] s32
    for at in mode.firstField until mode.firstField + mode.fieldCount
    {
        let channel = cast(u32, Bc6hFieldWords[at, 0])
        let field = readBc6hField!{Reader}(bits, Bc6hFieldWords[at, 1])
        components[channel] |= field << cast(u32, Bc6hFieldWords[at, 2])
    }

    let separated = index < 10
    let shape     = separated ? blockPartition(0, bits.read(5)) : BlockPartition{0, 1}
    let limit     = (1_s32 << mode.baseBits) - 1
    let endpoints = separated ? 4 : 2
    for channel in 3
    {
        let base = Signed ? extendBc6hSign(components[channel], mode.baseBits) : components[channel]
        components[channel] = expandBc6hEndpoint!{Signed}(base, mode.baseBits)
        for endpoint in 1 until endpoints
        {
            let offset = 3 * endpoint + channel
            var value  = components[offset]
            if Signed or mode.transformed
            {
                value = extendBc6hSign(value, mode.channelBits[channel])
            }

            if mode.transformed
            {
                value = (value + base) & limit
                #static if Signed
                {
                    value = extendBc6hSign(value, mode.baseBits)
                }
            }

            components[offset] = expandBc6hEndpoint!{Signed}(value, mode.baseBits)
        }
    }

    let width   = separated ? 3_u32 : 4_u32
    var indices = bits.indexStream()
    var anchors = shape.anchors
    var subsets = shape.subsets
    for pixel in 16
    {
        let indexWidth = width - (anchors & 1)
        let weight     = cast(s32, blockInterpolationWeight(width, indices.read(indexWidth)))
        let first      = (subsets & 1) * 6
        for channel in 3
        {
            let left  = components[first + channel]
            let right = components[first + 3 + channel]
            let value = (left * (64 - weight) + right * weight + 32) >> 6
            (deref output)[pixel, channel] = cast(Word, encodeBc6hHalf!{Signed}(value))
        }

        anchors >>= 1
        subsets >>= 2
    }
}

internal func decodeBc6hRange!{Signed: bool}(pixels: [..] u8, shape: *const BlockShape, source: [..] const u8)
{
    const PixelBytes = 6_u64
    let width   = shape.width
    let columns = shape.columns
    let stride  = shape.stride
    let height  = pixels.count / stride

    for blockY in (height + 3) / 4
    {
        let firstY    = blockY * 4
        let countY    = Math.min(4_u64, height - firstY)
        let sourceRow = source[blockY * columns * 16 to]
        for blockX in columns
        {
            let firstX   = blockX * 4
            let rowBytes = Math.min(4_u64, width - firstX) * PixelBytes
            var block: [16, 3] u16
            decodeBc6hBlock!{Signed}(sourceRow[blockX * 16 until (blockX + 1) * 16], ref block)
            let blockData = Slice.asBytes(block)
            for row in countY
            {
                let y    = shape.topDown ? height - 1 - firstY - row : firstY + row
                let into = y * stride + firstX * PixelBytes
                let from = row * 4 * PixelBytes
                Slice.copy(pixels[into until into + rowBytes], blockData[from until from + rowBytes])
            }
        }
    }
}
