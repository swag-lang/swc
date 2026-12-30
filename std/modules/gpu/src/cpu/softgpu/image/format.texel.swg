#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image

using Core

#[Swag.Inline]
private func packTexelBytes(first, second, third, fourth: u32)->u32
{
    return (first & 255) | ((second & 255) << 8) | ((third & 255) << 16) | (fourth << 24)
}

internal impl Format
{
    mtd decodeTexel(texel: [..] const u8)->Math.Vector4
    {
        switch me
        {
        case .Rgba8: let word = Math.readLittleEndian!{u32}(texel, 0)
            return {
                unorm8ToFloat(word & 255),
                unorm8ToFloat((word >> 8) & 255),
                unorm8ToFloat((word >> 16) & 255),
                unorm8ToFloat(word >> 24)}

        case .Bgra8: let word = Math.readLittleEndian!{u32}(texel, 0)
            return {
                unorm8ToFloat((word >> 16) & 255),
                unorm8ToFloat((word >> 8) & 255),
                unorm8ToFloat(word & 255),
                unorm8ToFloat(word >> 24)}

        case .Rgba8Srgb: let word = Math.readLittleEndian!{u32}(texel, 0)
            return {
                srgbToLinear(word & 255),
                srgbToLinear((word >> 8) & 255),
                srgbToLinear((word >> 16) & 255),
                unorm8ToFloat(word >> 24)}

        case .Rgba16Float: return halvesToFloats(Math.readLittleEndian!{u64}(texel, 0))

        case .Rgba32Float: let words = Slice.loadAt!{#type [4] u32}(texel)
            return {
                cast #bit (f32, Math.littleEndianToNative(words[0])),
                cast #bit (f32, Math.littleEndianToNative(words[1])),
                cast #bit (f32, Math.littleEndianToNative(words[2])),
                cast #bit (f32, Math.littleEndianToNative(words[3]))}

        case .Rg16Float: return {halfToFloat(readU16(texel, 0)), halfToFloat(readU16(texel, 2)), 0, 1}
        case .Depth32Float, .R32Float: return {readF32(texel, 0), 0, 0, 1}
        case .R8:        return {unorm8ToFloat(cast(u32, texel[0])), 0, 0, 1}
        case .R16Float:  return {halfToFloat(readU16(texel, 0)), 0, 0, 1}
        case .R16Unorm:  return {cast(f32, readU16(texel, 0)) / 65535, 0, 0, 1}
        case .Rg32Float: return {readF32(texel, 0), readF32(texel, 4), 0, 1}
        case .R32Uint:   return {cast(f32, Math.readLittleEndian!{u32}(texel, 0)), 0, 0, 1}
        case .Rg32Uint:  return {cast(f32, Math.readLittleEndian!{u32}(texel, 0)), cast(f32, Math.readLittleEndian!{u32}(texel, 4)), 0, 1}

        case .Rg11B10Float: let word = Math.readLittleEndian!{u32}(texel, 0)
            return {
                decodeSmallFloat(word & 0x7FF, 6),
                decodeSmallFloat((word >> 11) & 0x7FF, 6),
                decodeSmallFloat(word >> 22, 5),
                1}

        case .Rgb10A2: let word = Math.readLittleEndian!{u32}(texel, 0)
            return {
                cast(f32, word & 0x3FF) / 1023,
                cast(f32, (word >> 10) & 0x3FF) / 1023,
                cast(f32, (word >> 20) & 0x3FF) / 1023,
                cast(f32, word >> 30) / 3}

        default: return {0, 0, 0, 0}
        }
    }

    mtd encodeTexel(texel: [..] u8, value: Math.Vector4)
    {
        switch me
        {
        case .Rgba8:
            Math.writeLittleEndian!{u32}(texel, 0, packTexelBytes(
                toUnorm(value.x, 255), toUnorm(value.y, 255), toUnorm(value.z, 255), toUnorm(value.w, 255)))

        case .Bgra8:
            Math.writeLittleEndian!{u32}(texel, 0, packTexelBytes(
                toUnorm(value.z, 255), toUnorm(value.y, 255), toUnorm(value.x, 255), toUnorm(value.w, 255)))

        case .Rgba8Srgb:
            Math.writeLittleEndian!{u32}(texel, 0, packTexelBytes(
                linearToSrgb(value.x), linearToSrgb(value.y), linearToSrgb(value.z), toUnorm(value.w, 255)))

        case .Rgba16Float:
            let red   = cast(u64, floatToHalf(value.x))
            let green = cast(u64, floatToHalf(value.y))
            let blue  = cast(u64, floatToHalf(value.z))
            let alpha = cast(u64, floatToHalf(value.w))
            Math.writeLittleEndian!{u64}(texel, 0, red | (green << 16) | (blue << 32) | (alpha << 48))

        case .Rgba32Float:
            let words = [
                Math.nativeToLittleEndian(cast #bit (u32, value.x)),
                Math.nativeToLittleEndian(cast #bit (u32, value.y)),
                Math.nativeToLittleEndian(cast #bit (u32, value.z)),
                Math.nativeToLittleEndian(cast #bit (u32, value.w))]
            Slice.storeAt(texel, 0, words)

        case .Rg16Float:
            writeU16(texel, 0, floatToHalf(value.x))
            writeU16(texel, 2, floatToHalf(value.y))

        case .Depth32Float, .R32Float:
            Math.writeLittleEndian!{u32}(texel, 0, cast #bit (u32, value.x))

        case .R8:
            texel[0] = cast #wrap (u8, toUnorm(value.x, 255))

        case .R16Float:
            writeU16(texel, 0, floatToHalf(value.x))

        case .R16Unorm:
            writeU16(texel, 0, cast(u16, toUnorm(value.x, 65535)))

        case .Rg32Float:
            Math.writeLittleEndian!{u32}(texel, 0, cast #bit (u32, value.x))
            Math.writeLittleEndian!{u32}(texel, 4, cast #bit (u32, value.y))

        case .R32Uint:
            Math.writeLittleEndian!{u32}(texel, 0, toUint(value.x))

        case .Rg32Uint:
            Math.writeLittleEndian!{u32}(texel, 0, toUint(value.x))
            Math.writeLittleEndian!{u32}(texel, 4, toUint(value.y))

        case .Rg11B10Float:
            let red   = encodePackedChannel(value.x, 6)
            let green = encodePackedChannel(value.y, 6)
            let blue  = encodePackedChannel(value.z, 5)
            Math.writeLittleEndian!{u32}(texel, 0, red | (green << 11) | (blue << 22))

        case .Rgb10A2:
            let red   = toUnorm(value.x, 1023)
            let green = toUnorm(value.y, 1023)
            let blue  = toUnorm(value.z, 1023)
            let alpha = toUnorm(value.w, 3)
            Math.writeLittleEndian!{u32}(texel, 0, red | (green << 10) | (blue << 20) | (alpha << 30))

        default:
            break
        }
    }

    mtd decodeTexelUint(texel: [..] const u8)->[4] u32
    {
        switch me
        {
        case .R32Uint:
            return [Math.readLittleEndian!{u32}(texel, 0), 0, 0, 1]

        case .Rg32Uint:
            return [Math.readLittleEndian!{u32}(texel, 0), Math.readLittleEndian!{u32}(texel, 4), 0, 1]

        default:
            let value = me.decodeTexel(texel)
            return [
                cast #bit (u32, value.x),
                cast #bit (u32, value.y),
                cast #bit (u32, value.z),
                cast #bit (u32, value.w)]
        }
    }

    mtd encodeTexelUint(texel: [..] u8, value: [4] u32)
    {
        switch me
        {
        case .R32Uint: Math.writeLittleEndian!{u32}(texel, 0, value[0])

        case .Rg32Uint: Math.writeLittleEndian!{u32}(texel, 0, value[0])
            Math.writeLittleEndian!{u32}(texel, 4, value[1])

        default: let components: Math.Vector4 = {
            cast #bit (f32, value[0]),
            cast #bit (f32, value[1]),
            cast #bit (f32, value[2]),
            cast #bit (f32, value[3])}

            me.encodeTexel(texel, components)
        }
    }
}
