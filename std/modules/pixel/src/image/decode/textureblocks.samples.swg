//! Format: One- and two-channel texture blocks whose samples exceed unsigned bytes.
//! Supported: Signed BC4 and BC5, and unsigned and signed EAC R11 and RG11 blocks.
//! Role: This file reconstructs 16-bit or half-float samples from blocks of eight interpolated values.
//
#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Math

const SampleBlockBytes = 8_u64

func isSampleFormat(format: Format)->bool
{
    switch format
    {
    case .BC4Signed, .BC5Signed, .EacR11, .EacR11Signed, .EacRg11, .EacRg11Signed: return true
    default: return false
    }
}

func isTwoChannelSampleFormat(format: Format)->bool => format == .BC5Signed or format == .EacRg11 or format == .EacRg11Signed

#[Swag.Inline]
func signedBlockByte(code: u32)->s32 => cast(s32, code ^ 128) - 128

// Computes the eight values of a signed BC4 block as half floats.
func signedAlphaPalette(source: [..] const u8)->[8] u16
{
    let firstCode  = signedBlockByte(cast(u32, source[0]))
    let secondCode = signedBlockByte(cast(u32, source[1]))
    let first = Math.max(firstCode, -127_s32)
    let second = Math.max(secondCode, -127_s32)

    // The stored codes select the layout, so -127 followed by -128 still uses eight levels.
    let steps = firstCode > secondCode ? 7_s32 : 5
    let scale = cast(f32, 127 * steps)
    var result: [8] u16
    result[0] = floatToHalf(cast(f32, first) / 127)
    result[1] = floatToHalf(cast(f32, second) / 127)
    for i in 1 until steps
    {
        result[i + 1] = floatToHalf(cast(f32, first * (steps - i) + second * i) / scale)
    }

    if steps == 5
    {
        result[6] = 0xBC00
        result[7] = 0x3C00
    }

    return result
}

#[Swag.Inline]
func eacSampleBase(code: u32, signed: bool)->s32 =>
    signed ? Math.max(signedBlockByte(code), -127_s32) * 8 : cast(s32, code) * 8 + 4

// The stored multiplier zero stands for one eighth.
#[Swag.Inline]
func eacSampleScale(info: u32)->s32
{
    let multiplier = cast(s32, info >> 4)
    return multiplier != 0 ? multiplier * 8 : 1
}

#[Swag.Inline]
func eacUnorm16(value: s32)->u32 => (cast(u32, Math.clamp(value, 0, 2047)) * 65535 + 1023) / 2047

// Computes the eight values of an EAC block, as half floats when signed and as UNORM16 otherwise.
func eacPalette!{Signed: bool}(source: [..] const u8)->[8] u16
{
    let info  = cast(u32, source[1])
    let table = info & 15
    let scale = eacSampleScale(info)
    let base  = eacSampleBase(cast(u32, source[0]), Signed)
    var result: [8] u16
    for i in 8
    {
        let value = base + EacModifiers[table, i] * scale
        #static if Signed
        {
            result[i] = floatToHalf(cast(f32, Math.clamp(value, -1023, 1023)) / 1023)
        }
        else
        {
            result[i] = cast(u16, eacUnorm16(value))
        }
    }

    return result
}

func decodeSampleBlock!{FMT: Format}(source: [..] const u8, samples: *[16] u16)
{
    #static if FMT == .BC4Signed or FMT == .BC5Signed
    {
        let palette = signedAlphaPalette(source)
        let indices = loadAlphaBits(source) >> 16
        for i in 16_u64
        {
            (deref samples)[i] = palette[(indices >> (3 * i)) & 7]
        }
    }
    else
    {
        // Selectors are big-endian and run down each column.
        let palette   = eacPalette!{FMT == .EacR11Signed or FMT == .EacRg11Signed}(source)
        let selectors = Swag.byteSwap(loadAlphaBits(source))
        for i in 16_u64
        {
            (deref samples)[i] = palette[(selectors >> (45 - 3 * ((i & 3) * 4 + i / 4))) & 7]
        }
    }
}

func decodeSampleRange!{FMT: Format}(pixels: [..] u8, shape: *const BlockShape, source: [..] const u8)
{
    const Pair     = isTwoChannelSampleFormat(FMT)
    const Channels = Pair ? 3_u64 : 1
    const OneBlock = Pair ? 2 * SampleBlockBytes : SampleBlockBytes
    let width   = shape.width
    let columns = shape.columns
    let stride  = shape.stride
    let height  = pixels.count / stride
    for blockY in (height + 3) / 4
    {
        let firstY    = blockY * 4
        let countY    = Math.min(4_u64, height - firstY)
        let sourceRow = source[blockY * columns * OneBlock to][until columns * OneBlock]
        for blockX in columns
        {
            let firstX = blockX * 4
            let countX = Math.min(4_u64, width - firstX)
            let block  = sourceRow[blockX * OneBlock to][until OneBlock]
            var red, green: [16] u16
            decodeSampleBlock!{FMT}(block, ref red)
            #static if Pair
            {
                decodeSampleBlock!{FMT}(block[SampleBlockBytes to], ref green)
            }

            for row in countY
            {
                let y      = shape.topDown ? height - 1 - firstY - row : firstY + row
                let target = pixels[y * stride + firstX * Channels * 2 to][until countX * Channels * 2]
                for x in countX
                {
                    #static if Pair
                    {
                        Slice.storeAt(target, x * 6, red[row * 4 + x])
                        Slice.storeAt(target, x * 6 + 2, green[row * 4 + x])
                        Slice.storeAt(target, x * 6 + 4, 0_u16)
                    }
                    else
                    {
                        Slice.storeAt(target, x * 2, red[row * 4 + x])
                    }
                }
            }
        }
    }
}
