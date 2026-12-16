#global namespace Spirv

using Swag, Core

// TEMP shim: removed at integration. The transcendental functions of GLSL.std.450 call the
// platform math of the compiler here, whose results are not reproducible across hosts. The
// integrator replaces the bodies of these functions, and nothing else uses them, by the
// functions of SoftGpu.Det, which are specified to give identical bits on every host.

// TEMP shim: removed at integration.
func detSin(x: f32)->f32 => Swag.sin(x)

// TEMP shim: removed at integration.
func detCos(x: f32)->f32 => Swag.cos(x)

// TEMP shim: removed at integration.
func detTan(x: f32)->f32 => Swag.tan(x)

// TEMP shim: removed at integration.
func detAsin(x: f32)->f32 => Swag.asin(x)

// TEMP shim: removed at integration.
func detAcos(x: f32)->f32 => Swag.acos(x)

// TEMP shim: removed at integration.
func detAtan(x: f32)->f32 => Swag.atan(x)

// TEMP shim: removed at integration.
func detAtan2(y, x: f32)->f32 => Swag.atan2(y, x)

// TEMP shim: removed at integration.
func detSinh(x: f32)->f32 => Swag.sinh(x)

// TEMP shim: removed at integration.
func detCosh(x: f32)->f32 => Swag.cosh(x)

// TEMP shim: removed at integration.
func detTanh(x: f32)->f32 => Swag.tanh(x)

// TEMP shim: removed at integration.
func detAsinh(x: f32)->f32 => Swag.log(x + Swag.sqrt(x * x + 1.0))

// TEMP shim: removed at integration.
func detAcosh(x: f32)->f32 => Swag.log(x + Swag.sqrt(x * x - 1.0))

// TEMP shim: removed at integration.
func detAtanh(x: f32)->f32 => 0.5 * Swag.log((1.0 + x) / (1.0 - x))

// TEMP shim: removed at integration.
func detExp(x: f32)->f32 => Swag.exp(x)

// TEMP shim: removed at integration.
func detExp2(x: f32)->f32 => Swag.exp2(x)

// TEMP shim: removed at integration.
func detLog(x: f32)->f32 => Swag.log(x)

// TEMP shim: removed at integration.
func detLog2(x: f32)->f32 => Swag.log2(x)

// TEMP shim: removed at integration.
func detPow(x, y: f32)->f32 => Swag.pow(x, y)

// TEMP shim: removed at integration. Fused multiply-add through binary64: the product is exact
// there and the sum rounds once to 53 bits before the final rounding to binary32.
func detFma(a, b, c: f32)->f32 => cast(f32, cast(f64, a) * cast(f64, b) + cast(f64, c))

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
