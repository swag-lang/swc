#global internal

// Converts an unsigned float of `mantissaBits` bits of mantissa and five bits of exponent, as
// packed in `B10G11R11_UFLOAT`, to a float.
func smallFloatToFloat(bits: u32, mantissaBits: u32)->f32
{
    let exponent = (bits >> mantissaBits) & 0x1F
    let mantissa = bits & ((1_u32 << mantissaBits) - 1)
    var result: u32
    if exponent == 0x1F
    {
        result = 0x7F800000 | (mantissa << (23 - mantissaBits))
    }
    else if exponent
    {
        result = ((exponent + 112) << 23) | (mantissa << (23 - mantissaBits))
    }
    else if mantissa
    {
        // A subnormal value: mantissa times two to the power of -14 - mantissaBits.
        return cast(f32, mantissa) / cast(f32, 1_u32 << (14 + mantissaBits))
    }

    return deref cast(*f32, ref result)
}

// Converts an IEEE 754 half float to a float.
public func halfToFloat(bits: u16)->f32
{
    let sign     = cast(u32, bits & 0x8000) << 16
    let exponent = cast(u32, (bits >> 10) & 0x1F)
    var mantissa = cast(u32, bits & 0x3FF)
    var result: u32
    if exponent == 0x1F
    {
        result = sign | 0x7F800000 | (mantissa << 13)
    }
    else if exponent
    {
        result = sign | ((exponent + 112) << 23) | (mantissa << 13)
    }
    else if mantissa
    {
        // A subnormal half becomes a normal float.
        var shift = 0_u32
        while not (mantissa & 0x400)
        {
            mantissa <<= 1
            shift    += 1
        }

        result = sign | ((113 - shift) << 23) | ((mantissa & 0x3FF) << 13)
    }
    else
    {
        result = sign
    }

    return deref cast(*f32, ref result)
}

// Reads the texel at `texel` of an image of `format` as four floats.
public func readTexel(format: TextureFormat, bytes: [*] const u8, texel: u64)->[4] f32
{
    var result: [4] f32 = [0, 0, 0, 1]
    switch format
    {
    case .Rgba8, .Rgba8Srgb:
        for channel in 4_u32
        {
            result[channel] = cast(f32, bytes[texel * 4 + channel]) / 255
        }

    case .Bgra8:
        let at = texel * 4
        result = [cast(f32, bytes[at + 2]) / 255, cast(f32, bytes[at + 1]) / 255,
                  cast(f32, bytes[at]) / 255, cast(f32, bytes[at + 3]) / 255]

    case .Rgba16Float:
        let halves = cast([*] const u16, bytes)
        for channel in 4_u32
        {
            result[channel] = halfToFloat(halves[texel * 4 + channel])
        }

    case .Rgba32Float:
        let floats = cast([*] const f32, bytes)
        for channel in 4_u32
        {
            result[channel] = floats[texel * 4 + channel]
        }

    case .Rg16Float:
        let halves = cast([*] const u16, bytes)
        result[0] = halfToFloat(halves[texel * 2])
        result[1] = halfToFloat(halves[texel * 2 + 1])

    case .Depth32Float, .R32Float:

        // Depth goes to red, as for the other formats without green, blue and alpha.
        result[0] = cast([*] const f32, bytes)[texel]

    case .R8:
        result[0] = cast(f32, bytes[texel]) / 255

    case .R16Unorm:
        result[0] = cast(f32, cast([*] const u16, bytes)[texel]) / 65535

    case .R16Float:
        result[0] = halfToFloat(cast([*] const u16, bytes)[texel])

    case .Rg32Float:
        let floats = cast([*] const f32, bytes)
        result[0] = floats[texel * 2]
        result[1] = floats[texel * 2 + 1]

    case .R32Uint:

        // Integers read as their value, not normalized.
        result[0] = cast(f32, cast([*] const u32, bytes)[texel])

    case .Rg32Uint:
        let words = cast([*] const u32, bytes)
        result[0] = cast(f32, words[texel * 2])
        result[1] = cast(f32, words[texel * 2 + 1])

    case .Rg11B10Float:
        let packed = cast([*] const u32, bytes)[texel]
        result[0] = smallFloatToFloat(packed & 0x7FF, 6)
        result[1] = smallFloatToFloat((packed >> 11) & 0x7FF, 6)
        result[2] = smallFloatToFloat(packed >> 22, 5)

    case .Rgb10A2:
        let packed = cast([*] const u32, bytes)[texel]
        result[0] = cast(f32, packed & 0x3FF) / 1023
        result[1] = cast(f32, (packed >> 10) & 0x3FF) / 1023
        result[2] = cast(f32, (packed >> 20) & 0x3FF) / 1023
        result[3] = cast(f32, packed >> 30) / 3

    // Block formats are never read back: readTextureTexels fails before reading them.
    case .Bc1, .Bc1Srgb, .Bc2, .Bc2Srgb, .Bc3, .Bc3Srgb, .Bc4, .Bc5, .Bc6hUfloat, .Bc6hSfloat,
         .Bc7, .Bc7Srgb, .Astc4x4, .Astc4x4Srgb, .Etc2Rgb, .Etc2RgbSrgb, .Etc2Rgba, .Etc2RgbaSrgb:
        break
    }

    return result
}
