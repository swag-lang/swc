#global #[Swag.StrictSafety]
#global public

using Swag

// Describes the channel set, sample representation, byte order, and storage class of a picture.
//
// Packed formats store consecutive pixel bytes. Planar YUV stores full-resolution luma
// beside two chroma planes. Chroma has half width in 4:2:0 and 4:2:2, and half height
// in 4:2:0. Ask [[Pixel.PixelFormat.isPacked]] before treating a format as bytes per pixel.
// [[Pixel.Image]] holds packed formats, and [[Pixel.YuvPlanarView]] describes planar pictures.
enum PixelFormat: u8
{
    // These five values retain their historical serialized identifiers.
    BGR8   = 0       // Blue, green, then red; 24 bits per pixel.
    BGRA8  = 1       // Blue, green, red, then alpha; 32 bits per pixel.
    RGB8   = 2       // Red, green, then blue; 24 bits per pixel.
    RGBA8  = 3       // Red, green, blue, then alpha; 32 bits per pixel.
    Yuv420 = 4       // Planar 4:2:0 luma and chroma; twelve bits per pixel on average.
    Gray8            // One unsigned normalized luminance channel; 8 bits per pixel.
    GrayAlpha8       // Unsigned normalized luminance then alpha; 16 bits per pixel.
    Gray16           // One native-endian unsigned normalized 16-bit luminance channel.
    GrayAlpha16      // Native-endian unsigned normalized 16-bit luminance then alpha.
    GrayF16          // One native-endian IEEE 754 binary16 luminance channel.
    GrayAlphaF16     // Native-endian IEEE 754 binary16 luminance then alpha.
    GrayF32          // One native-endian IEEE 754 binary32 luminance channel.
    GrayAlphaF32     // Native-endian IEEE 754 binary32 luminance then alpha.
    RGB16            // Red, green, then blue as native-endian unsigned normalized 16-bit samples.
    RGBA16           // Red, green, blue, then alpha as native-endian unsigned normalized 16-bit samples.
    RGBF16           // Red, green, then blue as native-endian IEEE 754 binary16 samples.
    RGBAF16          // Red, green, blue, then alpha as native-endian IEEE 754 binary16 samples.
    RGBF32           // Red, green, then blue as native-endian IEEE 754 binary32 samples.
    RGBAF32          // Red, green, blue, then alpha as native-endian IEEE 754 binary32 samples.
    Yuv444           // Planar 4:4:4 luma and chroma; twenty-four bits per pixel.
    Yuv422           // Planar 4:2:2 luma and chroma; sixteen bits per pixel on average.
}

// States how RGB samples relate to alpha in formats that store alpha.
enum AlphaMode: u8
{
    Straight          // RGB retains the unassociated source color independently of alpha.
    Premultiplied     // RGB is multiplied by alpha and is zero when alpha is zero.
}

// States what the color samples of an image measure.
//
// Alpha is coverage in every encoding.
enum ColorEncoding: u8
{
    Unspecified     // The source does not say. The samples are shown as encoded sRGB values.
    Srgb            // Encoded with the sRGB curve, as displays expect.
    Linear          // Proportional to light over the sRGB primaries, with one as the diffuse white. Only floating-point formats use it.
}

impl PixelFormat
{
    internal mtd chromaWidth(width: s32)->s32 => me == .Yuv444 ? width : width / 2 + width % 2

    internal mtd chromaHeight(height: s32)->s32 => me == .Yuv420 ? height / 2 + height % 2 : height

    // Reports whether one pixel occupies a whole number of consecutive bytes.
    //
    // Everything that walks a picture by [[Pixel.Image.bytesPerPixel]] and
    // [[Pixel.Image.rowStride]] needs this to hold. A planar format is carried by a texture and
    // by [[Pixel.YuvPlanarView]], never by an image.
    #[ConstExpr]
    mtd isPacked()->bool
        where never writes
    {
        switch #complete me
        {
        case .Gray8:        return true
        case .GrayAlpha8:   return true
        case .Gray16:       return true
        case .GrayAlpha16:  return true
        case .GrayF16:      return true
        case .GrayAlphaF16: return true
        case .GrayF32:      return true
        case .GrayAlphaF32: return true
        case .BGR8:         return true
        case .BGRA8:        return true
        case .RGB8:         return true
        case .RGBA8:        return true
        case .RGB16:        return true
        case .RGBA16:       return true
        case .RGBF16:       return true
        case .RGBAF16:      return true
        case .RGBF32:       return true
        case .RGBAF32:      return true
        case .Yuv420, .Yuv422, .Yuv444: return false
        }
    }

    // Returns the number of bits one pixel occupies on average.
    //
    // A planar format answers its average, which is not the size of anything addressable: twelve
    // bits is what 4:2:0 costs per pixel over a whole picture.
    #[ConstExpr]
    mtd bitsPerPixel()->u8
        where never writes
    {
        switch #complete me
        {
        case .Gray8:        return 8
        case .GrayAlpha8:   return 16
        case .Gray16:       return 16
        case .GrayAlpha16:  return 32
        case .GrayF16:      return 16
        case .GrayAlphaF16: return 32
        case .GrayF32:      return 32
        case .GrayAlphaF32: return 64
        case .BGR8:         return 24
        case .BGRA8:        return 32
        case .RGB8:         return 24
        case .RGBA8:        return 32
        case .RGB16:        return 48
        case .RGBA16:       return 64
        case .RGBF16:       return 48
        case .RGBAF16:      return 64
        case .RGBF32:       return 96
        case .RGBAF32:      return 128
        case .Yuv420:       return 12
        case .Yuv422:       return 16
        case .Yuv444:       return 24
        }
    }

    // Returns the number of stored color channels.
    #[ConstExpr]
    mtd channels()->u8
        where never writes
    {
        switch #complete me
        {
        case .Gray8:        return 1
        case .GrayAlpha8:   return 2
        case .Gray16:       return 1
        case .GrayAlpha16:  return 2
        case .GrayF16:      return 1
        case .GrayAlphaF16: return 2
        case .GrayF32:      return 1
        case .GrayAlphaF32: return 2
        case .BGR8:         return 3
        case .BGRA8:        return 4
        case .RGB8:         return 3
        case .RGBA8:        return 4
        case .RGB16:        return 3
        case .RGBA16:       return 4
        case .RGBF16:       return 3
        case .RGBAF16:      return 4
        case .RGBF32:       return 3
        case .RGBAF32:      return 4
        case .Yuv420, .Yuv422, .Yuv444: return 3
        }
    }

    // Returns the bit depth of each channel.
    #[ConstExpr]
    mtd bitDepth()->u8
        where never writes
    {
        switch #complete me
        {
        case .Gray8:        return 8
        case .GrayAlpha8:   return 8
        case .Gray16:       return 16
        case .GrayAlpha16:  return 16
        case .GrayF16:      return 16
        case .GrayAlphaF16: return 16
        case .GrayF32:      return 32
        case .GrayAlphaF32: return 32
        case .BGR8:         return 8
        case .BGRA8:        return 8
        case .RGB8:         return 8
        case .RGBA8:        return 8
        case .RGB16:        return 16
        case .RGBA16:       return 16
        case .RGBF16:       return 16
        case .RGBAF16:      return 16
        case .RGBF32:       return 32
        case .RGBAF32:      return 32
        case .Yuv420, .Yuv422, .Yuv444: return 8
        }
    }

    // Reports whether the format stores an alpha channel.
    #[ConstExpr]
    mtd hasAlpha()->bool
        where never writes
    {
        switch #complete me
        {
        case .Gray8:        return false
        case .GrayAlpha8:   return true
        case .Gray16:       return false
        case .GrayAlpha16:  return true
        case .GrayF16:      return false
        case .GrayAlphaF16: return true
        case .GrayF32:      return false
        case .GrayAlphaF32: return true
        case .BGR8:         return false
        case .BGRA8:        return true
        case .RGB8:         return false
        case .RGBA8:        return true
        case .RGB16:        return false
        case .RGBA16:       return true
        case .RGBF16:       return false
        case .RGBAF16:      return true
        case .RGBF32:       return false
        case .RGBAF32:      return true
        case .Yuv420, .Yuv422, .Yuv444: return false
        }
    }

    // Reports whether channels use an IEEE floating-point representation.
    #[ConstExpr]
    mtd isFloat()->bool
        where never writes => me == .GrayF16 or
                              me == .GrayAlphaF16 or
                              me == .GrayF32 or
                              me == .GrayAlphaF32 or
                              me == .RGBF16 or
                              me == .RGBAF16 or
                              me == .RGBF32 or
                              me == .RGBAF32

    // Reports whether channels use one unsigned normalized integer representation.
    #[ConstExpr]
    mtd isNormalizedInteger()->bool => me.isPacked() and not me.isFloat()

    // Reports whether the format stores one luminance channel instead of separate RGB channels.
    #[ConstExpr]
    mtd isGrayscale()->bool => me == .Gray8 or
                                  me == .GrayAlpha8 or
                                  me == .Gray16 or
                                  me == .GrayAlpha16 or
                                  me == .GrayF16 or
                                  me == .GrayAlphaF16 or
                                  me == .GrayF32 or
                                  me == .GrayAlphaF32
}

// Normalize the hidden bit of a nonzero, finite binary32 magnitude, including subnormals.
private func unpackFloatSignificand(magnitude: u32)->struct { significand: u32, exponent: s32 }
{
    let exponent = magnitude >> 23
    let bits = magnitude & 0x7FFFFF
    if exponent != 0
    {
        return {bits | 0x800000, cast(s32, exponent) - 127}
    }
    let shift = Swag.leadingZeros(bits) - 8
    return {bits << shift, -126 - cast(s32, shift)}
}

// Computes the round-to-nearest-even quotient for a finite numerator and positive finite divisor.
internal func divideFiniteFloatBits(numerator, divisor: u32)->u32
{
    let sign = numerator & 0x80000000
    let magnitude = numerator & 0x7FFFFFFF
    if magnitude == 0
    {
        return sign
    }

    var left = unpackFloatSignificand(magnitude)
    let right = unpackFloatSignificand(divisor)
    var exponent = left.exponent - right.exponent
    if left.significand < right.significand
    {
        left.significand <<= 1
        exponent -= 1
    }

    if exponent > 127
    {
        return sign | 0x7F800000
    }
    if exponent < -150
    {
        return sign
    }
    if exponent == -150
    {
        // Exactly half the smallest subnormal rounds to signed zero.
        return sign | (left.significand == right.significand ? 0_u32 : 1_u32)
    }

    // Consume up to eight quotient bits per step. The remainder is below 2^24.
    var fraction = cast(u32, exponent < -126 ? exponent + 149 : 23)
    var quotient = 1_u32
    var remainder = left.significand - right.significand
    while fraction != 0
    {
        let step = fraction < 8 ? fraction : 8_u32
        let scaled = remainder << step
        let next = scaled / right.significand
        remainder = scaled - next * right.significand
        quotient = (quotient << step) | next
        fraction -= step
    }
    let twice = 2 * remainder
    if twice > right.significand or (twice == right.significand and (quotient & 1) != 0)
    {
        quotient += 1
    }

    // A significand carry rounds into the next exponent, including the first normal value.
    return sign | (exponent < -126 ? quotient : (cast(u32, exponent + 126) << 23) + quotient)
}

// Converts an IEEE 754 binary16 bit pattern to binary32, preserving signed zero,
// infinities, and NaN payload bits that fit in binary32.
internal func halfToFloat(value: u16)->f32 => halfBitsToFloat(cast(u32, value))

// Uses a word-sized bit pattern so packed GPU kernels need no 16-bit arithmetic.
internal func halfBitsToFloat(value: u32)->f32
{
    let sign     = (value & 0x8000) << 16
    let exponent = (value >> 10) & 0x1F
    var mantissa = value & 0x3FF
    var bits: u32
    if exponent == 0
    {
        if mantissa == 0
        {
            return cast #bit (f32, sign)
        }

        var unbiased = -14
        while (mantissa & 0x400) == 0
        {
            mantissa <<= 1
            unbiased -= 1
        }

        mantissa &= 0x3FF
        bits     = sign | (cast(u32, (unbiased + 127)) << 23) | (mantissa << 13)
    }
    else if exponent == 0x1F
    {
        bits = sign | 0x7F800000 | (mantissa << 13)
    }
    else
    {
        bits = sign | ((exponent + 112) << 23) | (mantissa << 13)
    }

    return cast #bit (f32, bits)
}

// Converts binary32 to IEEE 754 binary16 with round-to-nearest, ties-to-even.
// NaNs are canonicalized while their sign is preserved.
internal func floatToHalf(value: f32)->u16 => cast(u16, floatToHalfBits(value))

internal func floatToHalfBits(value: f32)->u32
{
    let bits     = cast #bit (u32, value)
    let sign     = (bits >> 16) & 0x8000
    let exponent = cast(s32, ((bits >> 23) & 0xFF))
    let mantissa = bits & 0x7FFFFF
    if exponent == 0xFF
    {
        return sign | (mantissa == 0 ? 0x7C00_u32 : 0x7E00_u32)
    }

    let unbiased = exponent - 127
    if unbiased > 15
    {
        return sign | 0x7C00
    }

    // At -25, values above the exact halfway point can still round to the smallest
    // subnormal. Smaller exponents are strictly below that midpoint.
    if unbiased < -25
    {
        return sign
    }

    if unbiased < -14
    {
        let significand = mantissa | 0x800000
        let shift       = cast(u32, (-unbiased - 1))
        var rounded     = significand >> shift
        let remainder   = significand & ((1_u32 << shift) - 1)
        let halfway     = 1_u32 << (shift - 1)
        if remainder > halfway or (remainder == halfway and (rounded & 1))
        {
            rounded += 1
        }

        return sign | rounded
    }

    var halfExponent = cast(u32, (unbiased + 15))
    var halfMantissa = mantissa >> 13
    let remainder    = mantissa & 0x1FFF
    if remainder > 0x1000 or (remainder == 0x1000 and (halfMantissa & 1))
    {
        halfMantissa += 1
        if halfMantissa == 0x400
        {
            halfMantissa = 0
            halfExponent += 1
            if halfExponent >= 0x1F
            {
                return sign | 0x7C00
            }
        }
    }

    return sign | (halfExponent << 10) | halfMantissa
}
