#global namespace Spirv

using Swag, Core

// TEMP shim: removed when SoftGpu.Image lands. The half-precision conversions belong to the Image
// layer; every other math function of the interpreter comes from SoftGpu.Det.

// TEMP shim: removed at integration. Converts binary32 to binary16 bits with round to nearest even.
func detFloatToHalf(value: f32)->u32
{
    let bits     = cast #bit (u32, value)
    let sign     = (bits >> 16) & 0x8000
    let exponent = cast(s32, (bits >> 23) & 0xFF)
    let mantissa = bits & 0x7F_FFFF
    if exponent == 255
    {
        if mantissa == 0
        {
            return sign | 0x7C00
        }
        return sign | 0x7E00 | (mantissa >> 13)
    }

    let unbiased = exponent - 127
    if unbiased > 15
    {
        return sign | 0x7C00
    }

    if unbiased >= -14
    {
        // Normal half: keep ten mantissa bits and round the rest to nearest even.
        var half = ((cast(u32, unbiased + 15)) << 10) | (mantissa >> 13)
        let rest = mantissa & 0x1FFF
        if rest > 0x1000 or (rest == 0x1000 and (half & 1) != 0)
        {
            half += 1
        }
        return sign | half
    }

    if unbiased < -25
    {
        return sign
    }

    // Subnormal half: shift the mantissa with its implicit bit.
    let full  = mantissa | 0x80_0000
    let shift = cast(u32, -14 - unbiased) + 13
    var half  = full >> shift
    let rest  = full & ((1_u32 << shift) - 1)
    let mid   = 1_u32 << (shift - 1)
    if rest > mid or (rest == mid and (half & 1) != 0)
    {
        half += 1
    }
    return sign | half
}

// TEMP shim: removed at integration. Converts binary16 bits to binary32.
func detHalfToFloat(half: u32)->f32
{
    let sign     = (half & 0x8000) << 16
    let exponent = (half >> 10) & 0x1F
    let mantissa = half & 0x3FF
    var bits     = 0_u32
    if exponent == 0
    {
        if mantissa == 0
        {
            bits = sign
        }
        else
        {
            // Normalize a subnormal half.
            var e = 113_u32
            var m = mantissa
            while (m & 0x400) == 0
            {
                m <<= 1
                e -= 1
            }

            bits = sign | (e << 23) | ((m & 0x3FF) << 13)
        }
    }
    else if exponent == 31
    {
        bits = sign | 0x7F80_0000 | (mantissa << 13)
    }
    else
    {
        bits = sign | ((exponent + 112) << 23) | (mantissa << 13)
    }

    return cast #bit (f32, bits)
}
