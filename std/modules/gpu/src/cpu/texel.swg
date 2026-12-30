#global internal
#global namespace CpuTexel

using Core, Core.Math

// The texels of the CPU device: their conversion to and from floats, and the filter that builds
// mip levels. Every operation is IEEE 754 binary32 arithmetic in a fixed order, so the bytes are
// the same on every host. Conversions to a format round to nearest even; the sRGB transfer
// functions are tables, never `pow`.

// Linear value of each 8-bit sRGB code, rounded to binary32 from a computation in binary64.
public const SrgbToLinear: [256] f32 = #run linearValues()

// Thresholds between the linear values of consecutive sRGB codes: a linear value above
// threshold `i` encodes to a code above `i`.
const SrgbThresholds: [255] f32 = #run middleValues()

private func linearValues()->[256] f32
{
    var result: [256] f32
    for ref value, code in result
    {
        let encoded = cast(f64, code) / 255
        let linear  = encoded >= 0.04045 ? Swag.pow((encoded + 0.055) / 1.055, 2.4) : encoded / 12.92
        deref value = cast(f32, linear)
    }

    return result
}

private func middleValues()->[255] f32
{
    var result: [255] f32
    let values = linearValues()
    for ref value, code in result
    {
        deref value = cast(f32, (cast(f64, values[code]) + cast(f64, values[code + 1])) * 0.5)
    }

    return result
}

// Rounds a non-negative float below 2^32 to the nearest integer, ties to even.
func roundEven(value: f32)->u32
{
    var result = cast(u32, value)
    let rest   = value - cast(f32, result)
    if rest > 0.5 or (rest == 0.5 and (result & 1) != 0)
    {
        result += 1
    }

    return result
}

// Converts a float to an unsigned normalized integer of `maxValue`, clamping to the range.
public func unorm(value: f32, maxValue: u32)->u32
{
    if not (value > 0)
    {
        return 0
    }

    if value >= 1
    {
        return maxValue
    }

    return roundEven(value * cast(f32, maxValue))
}

// Converts a float to an unsigned integer, clamping to the range.
func uint(value: f32)->u32
{
    if not (value > 0)
    {
        return 0
    }

    if value >= 4294967040.0
    {
        return Swag.U32.Max
    }

    return cast(u32, value)
}

// Returns the 8-bit sRGB code of a linear value, the nearest code in linear terms.
func srgbEncode(value: f32)->u32
{
    if not (value > 0)
    {
        return 0
    }

    if value >= 1
    {
        return 255
    }

    var low  = 0_u32
    var high = 255_u32
    while low < high
    {
        let middle = (low + high) / 2
        if value > SrgbThresholds[middle]
        {
            low = middle + 1
        }
        else
        {
            high = middle
        }
    }

    return low
}

// Returns the bits of a float.
#[Swag.Inline]
func bitsOf(value: f32)->u32
{
    var copy = value
    return deref cast(*u32, ref copy)
}

// Converts a positive float, infinity included, to an unsigned float of five bits of exponent and
// `mantissaBits` of mantissa, rounding to nearest even. A value too large becomes infinity, or the
// largest finite value when `saturate` is set.
func packSmallFloat(value: f32, mantissaBits: u32, saturate: bool)->u32
{
    let bits     = bitsOf(value)
    let exponent = cast(s32, (bits >> 23) & 0xFF)
    let mantissa = bits & 0x7FFFFF
    let infinity = 0x1F_u32 << mantissaBits
    let largest  = (30_u32 << mantissaBits) | ((1_u32 << mantissaBits) - 1)
    if exponent == 0xFF
    {
        return infinity
    }

    let small     = exponent - 127 + 15
    let baseShift = 23 - mantissaBits
    var result    = 0_u32
    var rest      = 0_u32
    var halfway   = 0_u32
    if small >= 31
    {
        return saturate ? largest : infinity
    }
    else if small <= 0
    {
        // A subnormal result: the mantissa with its implicit one, shifted into place.
        let shift = baseShift + 1 + cast(u32, -small)
        if shift > 24
        {
            return 0
        }

        let full = mantissa | 0x800000
        result  = full >> shift
        rest    = full & ((1_u32 << shift) - 1)
        halfway = 1_u32 << (shift - 1)
    }
    else
    {
        result  = (cast(u32, small) << mantissaBits) | (mantissa >> baseShift)
        rest    = mantissa & ((1_u32 << baseShift) - 1)
        halfway = 1_u32 << (baseShift - 1)
    }

    if rest > halfway or (rest == halfway and (result & 1) != 0)
    {
        result += 1
    }

    if result >= infinity
    {
        return saturate ? largest : infinity
    }

    return result
}

// Converts a float to an IEEE 754 half float, rounding to nearest even.
public func floatToHalf(value: f32)->u16
{
    let sign = cast(u32, (bitsOf(value) >> 16) & 0x8000)
    if value != value
    {
        return cast(u16, sign | 0x7E00)
    }

    var magnitude = value
    if value < 0
    {
        magnitude = -value
    }

    return cast(u16, sign | packSmallFloat(magnitude, 10, false))
}

// Returns the bytes of one texel of `format` holding `value`, red first, as the device stores it.
//
// Block-compressed formats store nothing: they are never written texel by texel.
func encode(format: TextureFormat, value: [4] f32)->[16] u8
{
    var result: [16] u8
    switch format
    {
    case .Rgba8:
        for channel in 4
        {
            result[channel] = cast(u8, unorm(value[channel], 255))
        }

    case .Bgra8:
        result[0] = cast(u8, unorm(value[2], 255))
        result[1] = cast(u8, unorm(value[1], 255))
        result[2] = cast(u8, unorm(value[0], 255))
        result[3] = cast(u8, unorm(value[3], 255))

    case .Rgba8Srgb:
        for channel in 3
        {
            result[channel] = cast(u8, srgbEncode(value[channel]))
        }

        result[3] = cast(u8, unorm(value[3], 255))

    case .R8:
        result[0] = cast(u8, unorm(value[0], 255))

    case .R16Unorm:
        deref cast(*u16, result.buffer) = cast(u16, unorm(value[0], 65535))

    case .Rgba16Float, .Rg16Float, .R16Float:
        let halves = cast([*] u16, result.buffer)
        let count  = format == .Rgba16Float ? 4 : (format == .Rg16Float ? 2 : 1)
        for channel in count
        {
            halves[channel] = floatToHalf(value[channel])
        }

    case .Rgba32Float, .Rg32Float, .R32Float, .Depth32Float:
        let floats = cast([*] f32, result.buffer)
        let count  = format == .Rgba32Float ? 4 : (format == .Rg32Float ? 2 : 1)
        for channel in count
        {
            floats[channel] = value[channel]
        }

    case .R32Uint, .Rg32Uint:
        let words = cast([*] u32, result.buffer)
        let count = format == .Rg32Uint ? 2 : 1
        for channel in count
        {
            words[channel] = uint(value[channel])
        }

    case .Rg11B10Float:
        let packed = packSmallFloat(positive(value[0]), 6, true) |
                     (packSmallFloat(positive(value[1]), 6, true) << 11) |
                     (packSmallFloat(positive(value[2]), 5, true) << 22)
        deref cast(*u32, result.buffer) = packed

    case .Rgb10A2:
        let packed = unorm(value[0], 1023) |
                     (unorm(value[1], 1023) << 10) |
                     (unorm(value[2], 1023) << 20) |
                     (unorm(value[3], 3) << 30)
        deref cast(*u32, result.buffer) = packed

    default:
        break
    }

    return result
}

// Returns `value` for a positive float, zero for zero, a negative value or NaN, which an unsigned float lacks.
func positive(value: f32)->f32 => value > 0 ? value : 0

// Returns the four channels of texel `texel` of `bytes`, as `readTexel` reads them, except that an
// sRGB color is decoded to linear light.
func decode(format: TextureFormat, bytes: [*] const u8, texel: u64)->[4] f32
{
    var result = readTexel(format, bytes, texel)
    if format == .Rgba8Srgb
    {
        for channel in 3_u32
        {
            result[channel] = SrgbToLinear[bytes[texel * 4 + channel]]
        }
    }

    return result
}

// Fills `texels` texels of `bytes` with `value`.
func fill(format: TextureFormat, value: [4] f32, bytes: [*] u8, texels: u64)
{
    let size  = cast(u64, TextureFormat.bytesPerTexel(format))
    let texel = encode(format, value)
    for index in texels
    {
        Memory.copy(bytes + index * size, texel.buffer, size)
    }
}

// Reports whether mip levels of `format` are filtered: the other formats keep one texel of the
// level above, as integers and depths have no meaningful average.
func isFiltered(format: TextureFormat)->bool => not format.isInteger() and format != .Depth32Float and not format.isCompressed()

// Builds one image of a mip level from the image above it.
//
// `source` holds `sourceDepth` slices of `sourceWidth` by `sourceHeight` texels, `dest` holds
// `destDepth` slices of `destWidth` by `destHeight`, both first row first. A texel of the result
// is a trilinear blend of the eight texels around its center in the source, which is the average
// of a two by two block for sizes that halve. The weights and the sum run in a fixed order.
func downsample(format: TextureFormat, source: [..] const u8, sourceWidth, sourceHeight, sourceDepth: u32, dest: [..] u8, destWidth, destHeight, destDepth: u32)
{
    let size = cast(u64, TextureFormat.bytesPerTexel(format))
    if not isFiltered(format)
    {
        for z in destDepth
        {
            for y in destHeight
            {
                for x in destWidth
                {
                    let from = ((cast(u64, Math.min(z * 2, sourceDepth - 1)) * sourceHeight + Math.min(y * 2, sourceHeight - 1)) * sourceWidth + Math.min(x * 2, sourceWidth - 1)) * size
                    let dst  = ((cast(u64, z) * destHeight + y) * destWidth + x) * size
                    Memory.copy(dest.buffer + dst, source.buffer + from, size)
                }
            }
        }

        return
    }

    // The taps of an axis do not depend on the other two: they are found once.
    var columns: Array!{AxisTaps}
    columns.resize(destWidth)
    for x in destWidth
    {
        columns[x] = axisTaps(x, destWidth, sourceWidth)
    }

    // The unit value of each byte of a normalized texel, as `readTexel` divides it.
    var units: [256] f32
    for code in 256
    {
        units[code] = cast(f32, code) / 255
    }

    let bytes = format == .Rgba8 or format == .Rgba8Srgb
    for z in destDepth
    {
        let zt = axisTaps(z, destDepth, sourceDepth)
        for y in destHeight
        {
            let yt = axisTaps(y, destHeight, sourceHeight)
            for x in destWidth
            {
                let xt = columns[x]
                var sum: [4] f32
                for tz in 2
                {
                    for ty in 2
                    {
                        for tx in 2
                        {
                            let weight = (tx ? xt.weight : xt.rest) * (ty ? yt.weight : yt.rest) * (tz ? zt.weight : zt.rest)
                            if weight == 0
                            {
                                continue
                            }

                            let index = (cast(u64, tz ? zt.second : zt.first) * sourceHeight + (ty ? yt.second : yt.first)) * sourceWidth + (tx ? xt.second : xt.first)
                            var value: [4] f32
                            if bytes
                            {
                                let texel = source.buffer + index * 4
                                value = [units[texel[0]], units[texel[1]], units[texel[2]], units[texel[3]]]
                                if format == .Rgba8Srgb
                                {
                                    value[0] = SrgbToLinear[texel[0]]
                                    value[1] = SrgbToLinear[texel[1]]
                                    value[2] = SrgbToLinear[texel[2]]
                                }
                            }
                            else
                            {
                                value = decode(format, source.buffer, index)
                            }

                            for channel in 4
                            {
                                let product: f32 = value[channel] * weight
                                sum[channel] += product
                            }
                        }
                    }
                }

                let at = ((cast(u64, z) * destHeight + y) * destWidth + x) * size
                if format == .Rgba8
                {
                    dest.buffer[at]     = cast(u8, unorm(sum[0], 255))
                    dest.buffer[at + 1] = cast(u8, unorm(sum[1], 255))
                    dest.buffer[at + 2] = cast(u8, unorm(sum[2], 255))
                    dest.buffer[at + 3] = cast(u8, unorm(sum[3], 255))
                }
                else if format == .Rgba8Srgb
                {
                    dest.buffer[at]     = cast(u8, srgbEncode(sum[0]))
                    dest.buffer[at + 1] = cast(u8, srgbEncode(sum[1]))
                    dest.buffer[at + 2] = cast(u8, srgbEncode(sum[2]))
                    dest.buffer[at + 3] = cast(u8, unorm(sum[3], 255))
                }
                else
                {
                    let texel = encode(format, sum)
                    Memory.copy(dest.buffer + at, texel.buffer, size)
                }
            }
        }
    }
}

// The two source texels and the weights of the second and of the first that blend into one texel
// of an axis that shrinks.
struct AxisTaps
{
    first:  u32
    second: u32
    weight: f32     // Weight of the second texel.
    rest:   f32     // One minus that weight, the weight of the first.
}

// Returns the taps of texel `index` of an axis that shrinks from `sourceSize` to `destSize` texels.
func axisTaps(index, destSize, sourceSize: u32)->AxisTaps
{
    let (first, second, weight) = taps(index, destSize, sourceSize)
    return {first, second, weight, 1 - weight}
}

// Returns the two source texels and the weight of the second that blend into texel `index` of an
// axis that shrinks from `sourceSize` to `destSize` texels.
func taps(index, destSize, sourceSize: u32)->(u32, u32, f32)
{
    var position = (cast(f32, index) + 0.5) * cast(f32, sourceSize) / cast(f32, destSize) - 0.5
    if position < 0
    {
        position = 0
    }

    let first  = cast(u32, position)
    let weight = position - cast(f32, first)
    return (Math.min(first, sourceSize - 1), Math.min(first + 1, sourceSize - 1), weight)
}
