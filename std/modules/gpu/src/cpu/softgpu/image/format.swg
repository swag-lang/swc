#global namespace SoftGpu.Image
#global export

using Core

// Storage of a texel.
//
// Float and integer formats use little-endian IEEE or unsigned samples, a packed format is one
// little-endian 32-bit word whose first channel sits in the lowest bits, and a block-compressed
// format is made of four-by-four blocks, a row of blocks per four rows of texels. Channels a
// format lacks read as zero and alpha as one.
enum Format
{
    Rgba8            // Linear 8-bit red, green, blue and alpha, unsigned normalized.
    Rgba8Srgb        // sRGB-encoded 8-bit color with linear alpha, decoded to linear when read.
    Rgba16Float      // Red, green, blue and alpha as 16-bit half floats.
    Rgba32Float      // Red, green, blue and alpha as 32-bit floats.
    Rg16Float        // Red and green as 16-bit half floats.
    Depth32Float     // Depth as a 32-bit float.
    R8               // Red as an 8-bit unsigned normalized integer.
    R16Float         // Red as a 16-bit half float.
    R32Float         // Red as a 32-bit float.
    Rg32Float        // Red and green as 32-bit floats.
    R32Uint          // Red as a 32-bit unsigned integer.
    Rg32Uint         // Red and green as 32-bit unsigned integers.
    Rg11B10Float     // Packed unsigned floats: 11-bit red and green, 10-bit blue.
    Rgb10A2          // Packed unsigned normalized 10-bit red, green and blue and 2-bit alpha.
    Bc1              // BC1 blocks of 8 bytes with one-bit alpha.
    Bc1Srgb          // BC1 blocks holding sRGB color.
    Bc2              // BC2 blocks of 16 bytes: explicit four-bit alpha, then BC1 color.
    Bc2Srgb          // BC2 blocks holding sRGB color.
    Bc3              // BC3 blocks of 16 bytes: interpolated alpha, then BC1 color.
    Bc3Srgb          // BC3 blocks holding sRGB color.
    Bc4              // Unsigned BC4 blocks of 8 bytes, read as red.
    Bc5              // Unsigned BC5 blocks of 16 bytes, read as red and green.
    Bc6hUfloat       // BC6H blocks of 16 bytes holding unsigned HDR color.
    Bc6hSfloat       // BC6H blocks of 16 bytes holding signed HDR color.
    Bc7              // BC7 blocks of 16 bytes.
    Bc7Srgb          // BC7 blocks holding sRGB color.
    Astc4x4          // ASTC 4x4 LDR blocks of 16 bytes.
    Astc4x4Srgb      // ASTC 4x4 LDR blocks holding sRGB color.
    Etc2Rgb          // Opaque ETC2 RGB blocks of 8 bytes.
    Etc2RgbSrgb      // ETC2 RGB blocks holding sRGB color.
    Etc2Rgba         // ETC2 RGBA blocks of 16 bytes: EAC alpha, then ETC2 color.
    Etc2RgbaSrgb     // ETC2 RGBA blocks holding sRGB color.
    Bgra8            // Blue, green, red and alpha as 8-bit normalized channels.
    R16Unorm         // Red as a normalized unsigned 16-bit sample.
}

impl Format
{
    // Returns the size of one texel in bytes, or zero for a block-compressed format.
    func bytesPerTexel(me)->u32
    {
        switch me
        {
        case .R8: return 1
        case .R16Float, .R16Unorm: return 2

        case .Rgba8, .Rgba8Srgb, .Bgra8, .Rg16Float, .Depth32Float,
             .R32Float, .R32Uint, .Rg11B10Float, .Rgb10A2:
            return 4

        case .Rgba16Float, .Rg32Float, .Rg32Uint: return 8
        case .Rgba32Float: return 16
        default: return 0
        }
    }

    // Returns the size of one four-by-four block in bytes, or zero for a format stored texel by texel.
    func bytesPerBlock(me)->u32
    {
        switch me
        {
        case .Bc1, .Bc1Srgb, .Bc4, .Etc2Rgb, .Etc2RgbSrgb: return 8

        case .Bc2, .Bc2Srgb, .Bc3, .Bc3Srgb, .Bc5, .Bc6hUfloat, .Bc6hSfloat,
             .Bc7, .Bc7Srgb, .Astc4x4, .Astc4x4Srgb, .Etc2Rgba, .Etc2RgbaSrgb:
            return 16

        default: return 0
        }
    }

    // Reports whether the format stores four-by-four blocks rather than texels.
    func isCompressed(me)->bool => me.bytesPerBlock() != 0

    // Reports whether the format holds sRGB-encoded color that reads back as linear light.
    func isSrgb(me)->bool
    {
        switch me
        {
        case .Rgba8Srgb, .Bc1Srgb, .Bc2Srgb, .Bc3Srgb, .Bc7Srgb,
             .Astc4x4Srgb, .Etc2RgbSrgb, .Etc2RgbaSrgb:
            return true

        default: return false
        }
    }

    // Reports whether the format holds unsigned integers, read with [[Gpu.SoftGpu.Image.Texture.fetchUint]].
    func isInteger(me)->bool => me == .R32Uint or me == .Rg32Uint

    // Reports whether the format is a depth format.
    func isDepth(me)->bool => me == .Depth32Float

    // Returns the number of channels the format stores, from one to four.
    func channelCount(me)->u32
    {
        switch me
        {
        case .R8, .R16Float, .R16Unorm, .R32Float, .R32Uint, .Depth32Float, .Bc4: return 1
        case .Rg16Float, .Rg32Float, .Rg32Uint, .Bc5: return 2
        case .Rg11B10Float, .Bc6hUfloat, .Bc6hSfloat, .Etc2Rgb, .Etc2RgbSrgb:     return 3
        default: return 4
        }
    }

    // Returns the bytes of one `width` by `height` image of the format: its texels, or its blocks.
    func byteCount(me, width, height: u32)->u64
    {
        let block = me.bytesPerBlock()
        if block
        {
            return ((cast(u64, width) + 3) / 4) * ((cast(u64, height) + 3) / 4) * block
        }

        return cast(u64, width) * height * me.bytesPerTexel()
    }
}

impl Format
{
    // Reads one texel of a format stored texel by texel as four floats.
    //
    // An sRGB format decodes its color to linear light, and an integer format converts its
    // integers to floats. `texel` points to the first of `bytesPerTexel` bytes. A compressed
    // format has no texel layout and reads as transparent black.
    func decode(me, texel: [*] const u8)->Math.Vector4
    {
        switch me
        {
        case .Rgba8: return {
            unorm8ToFloat(cast(u32, texel[0])),
            unorm8ToFloat(cast(u32, texel[1])),
            unorm8ToFloat(cast(u32, texel[2])),
            unorm8ToFloat(cast(u32, texel[3]))}

        case .Bgra8: return {
            unorm8ToFloat(cast(u32, texel[2])),
            unorm8ToFloat(cast(u32, texel[1])),
            unorm8ToFloat(cast(u32, texel[0])),
            unorm8ToFloat(cast(u32, texel[3]))}

        case .Rgba8Srgb: return {
            srgbToLinear(cast(u32, texel[0])),
            srgbToLinear(cast(u32, texel[1])),
            srgbToLinear(cast(u32, texel[2])),
            unorm8ToFloat(cast(u32, texel[3]))}

        case .Rgba16Float: return halvesToFloats(texel)

        case .Rgba32Float: return {
            readF32(texel),
            readF32(texel + 4),
            readF32(texel + 8),
            readF32(texel + 12)}

        case .Rg16Float: return {halfToFloat(readU16(texel)), halfToFloat(readU16(texel + 2)), 0, 1}
        case .Depth32Float, .R32Float: return {readF32(texel), 0, 0, 1}
        case .R8:        return {unorm8ToFloat(cast(u32, texel[0])), 0, 0, 1}
        case .R16Float:  return {halfToFloat(readU16(texel)), 0, 0, 1}
        case .R16Unorm:  return {cast(f32, readU16(texel)) / 65535, 0, 0, 1}
        case .Rg32Float: return {readF32(texel), readF32(texel + 4), 0, 1}
        case .R32Uint:   return {cast(f32, Math.readLittleEndian!{u32}(texel)), 0, 0, 1}
        case .Rg32Uint:  return {cast(f32, Math.readLittleEndian!{u32}(texel)), cast(f32, Math.readLittleEndian!{u32}(texel + 4)), 0, 1}

        case .Rg11B10Float: let word = Math.readLittleEndian!{u32}(texel)
            return {
                decodeSmallFloat(word & 0x7FF, 6),
                decodeSmallFloat((word >> 11) & 0x7FF, 6),
                decodeSmallFloat(word >> 22, 5),
                1}

        case .Rgb10A2: let word = Math.readLittleEndian!{u32}(texel)
            return {
                cast(f32, word & 0x3FF) / 1023,
                cast(f32, (word >> 10) & 0x3FF) / 1023,
                cast(f32, (word >> 20) & 0x3FF) / 1023,
                cast(f32, word >> 30) / 3}

        default: return {0, 0, 0, 0}
        }
    }

    // Writes one texel of a format stored texel by texel from four floats.
    //
    // Unsigned normalized channels are clamped to zero to one and rounded to nearest even, floats
    // round to nearest even, and an sRGB format encodes its color from linear light with
    // the sRGB transfer function. A channel the format lacks is dropped. Packed unsigned
    // floats clamp negative values and NaN to zero and saturate overflow to their largest finite value.
    // A compressed format ignores the write.
    func encode(me, texel: [*] u8, value: Math.Vector4)
    {
        switch me
        {
        case .Rgba8:
            texel[0] = cast #wrap (u8, toUnorm(value.x, 255))
            texel[1] = cast #wrap (u8, toUnorm(value.y, 255))
            texel[2] = cast #wrap (u8, toUnorm(value.z, 255))
            texel[3] = cast #wrap (u8, toUnorm(value.w, 255))

        case .Bgra8:
            texel[0] = cast #wrap (u8, toUnorm(value.z, 255))
            texel[1] = cast #wrap (u8, toUnorm(value.y, 255))
            texel[2] = cast #wrap (u8, toUnorm(value.x, 255))
            texel[3] = cast #wrap (u8, toUnorm(value.w, 255))

        case .Rgba8Srgb:
            texel[0] = cast #wrap (u8, linearToSrgb(value.x))
            texel[1] = cast #wrap (u8, linearToSrgb(value.y))
            texel[2] = cast #wrap (u8, linearToSrgb(value.z))
            texel[3] = cast #wrap (u8, toUnorm(value.w, 255))

        case .Rgba16Float:
            writeU16(texel, floatToHalf(value.x))
            writeU16(texel + 2, floatToHalf(value.y))
            writeU16(texel + 4, floatToHalf(value.z))
            writeU16(texel + 6, floatToHalf(value.w))

        case .Rgba32Float:
            Math.writeLittleEndian!{u32}(texel, cast #bit (u32, value.x))
            Math.writeLittleEndian!{u32}(texel + 4, cast #bit (u32, value.y))
            Math.writeLittleEndian!{u32}(texel + 8, cast #bit (u32, value.z))
            Math.writeLittleEndian!{u32}(texel + 12, cast #bit (u32, value.w))

        case .Rg16Float:
            writeU16(texel, floatToHalf(value.x))
            writeU16(texel + 2, floatToHalf(value.y))

        case .Depth32Float, .R32Float:
            Math.writeLittleEndian!{u32}(texel, cast #bit (u32, value.x))

        case .R8:
            texel[0] = cast #wrap (u8, toUnorm(value.x, 255))

        case .R16Float:
            writeU16(texel, floatToHalf(value.x))

        case .R16Unorm:
            writeU16(texel, cast(u16, toUnorm(value.x, 65535)))

        case .Rg32Float:
            Math.writeLittleEndian!{u32}(texel, cast #bit (u32, value.x))
            Math.writeLittleEndian!{u32}(texel + 4, cast #bit (u32, value.y))

        case .R32Uint:
            Math.writeLittleEndian!{u32}(texel, toUint(value.x))

        case .Rg32Uint:
            Math.writeLittleEndian!{u32}(texel, toUint(value.x))
            Math.writeLittleEndian!{u32}(texel + 4, toUint(value.y))

        case .Rg11B10Float:
            let red   = encodePackedChannel(value.x, 6)
            let green = encodePackedChannel(value.y, 6)
            let blue  = encodePackedChannel(value.z, 5)
            Math.writeLittleEndian!{u32}(texel, red | (green << 11) | (blue << 22))

        case .Rgb10A2:
            let red   = toUnorm(value.x, 1023)
            let green = toUnorm(value.y, 1023)
            let blue  = toUnorm(value.z, 1023)
            let alpha = toUnorm(value.w, 3)
            Math.writeLittleEndian!{u32}(texel, red | (green << 10) | (blue << 20) | (alpha << 30))

        default:
            break
        }
    }

    // Reads one texel as four unsigned integers.
    //
    // An integer format returns its channels, a missing channel is zero and alpha is one. Any
    // other format returns the bit patterns of the floats [[Gpu.SoftGpu.Image.Format.decode]] reads.
    func decodeUint(me, texel: [*] const u8)->[4] u32
    {
        switch me
        {
        case .R32Uint:
            return [Math.readLittleEndian!{u32}(texel), 0, 0, 1]

        case .Rg32Uint:
            return [Math.readLittleEndian!{u32}(texel), Math.readLittleEndian!{u32}(texel + 4), 0, 1]

        default:
            let value = me.decode(texel)
            return [
                cast #bit (u32, value.x),
                cast #bit (u32, value.y),
                cast #bit (u32, value.z),
                cast #bit (u32, value.w)]
        }
    }

    // Writes one texel from four unsigned integers.
    //
    // An integer format stores its channels. Any other format takes the integers as float bit
    // patterns and stores them as [[Gpu.SoftGpu.Image.Format.encode]] does.
    func encodeUint(me, texel: [*] u8, value: [4] u32)
    {
        switch me
        {
        case .R32Uint: Math.writeLittleEndian!{u32}(texel, value[0])

        case .Rg32Uint: Math.writeLittleEndian!{u32}(texel, value[0])
            Math.writeLittleEndian!{u32}(texel + 4, value[1])

        default: let components: Math.Vector4 = {
            cast #bit (f32, value[0]),
            cast #bit (f32, value[1]),
            cast #bit (f32, value[2]),
            cast #bit (f32, value[3])}

            me.encode(texel, components)
        }
    }
}
