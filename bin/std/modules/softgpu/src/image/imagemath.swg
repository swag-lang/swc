#global namespace Image
#global internal

// Deterministic scalar helpers of the image layer.
//
// Everything here is built from add, subtract, multiply, divide, compare and conversions on
// `f32` plus integer operations, so each result is the same on every host. The integrator can
// swap the logarithm and exponential for `SoftGpu.Det` by editing this file only.

// The release compiler fuses a product and a sum into one rounding and assumes no NaN or infinity,
// so every sum of products below goes through `Swag.mulAdd`, which rounds the product first, and
// finiteness is read from the exponent bits, never from a comparison.
func isNanF(x: f32)->bool
{
    return (cast #bit (u32, x) & 0x7FFFFFFF) > 0x7F800000
}

// Largest magnitude below which every `f32` has a fractional part.
const FloatIntegerLimit = 8388608.0_f32

// Returns the largest integer value not above `x`; NaN reads as zero.
func floorF(x: f32)->f32
{
    if isNanF(x)
    {
        return 0
    }

    if x >= FloatIntegerLimit or x <= -FloatIntegerLimit
    {
        return x
    }

    let truncated = cast(f32, cast(s32, x))
    return truncated > x ? truncated - 1 : truncated
}

// Returns `floor(x)` as an integer, saturated to plus or minus 2^30; NaN reads as zero.
func floorS(x: f32)->s32
{
    if isNanF(x)
    {
        return 0
    }

    if x >= 1073741824.0
    {
        return 1073741824
    }

    if x <= -1073741824.0
    {
        return -1073741824
    }

    return cast(s32, floorF(x))
}

// Rounds to the nearest integer, ties to even, saturated to plus or minus 2^30; NaN reads as zero.
func roundEvenS(x: f32)->s32
{
    let low  = floorS(x)
    let diff = x - cast(f32, low)
    if diff < 0.5
    {
        return low
    }

    if diff > 0.5
    {
        return low + 1
    }

    return (low & 1) == 0 ? low : low + 1
}

// Clamps `x` to the zero to one range; NaN reads as zero.
func saturateF(x: f32)->f32
{
    if isNanF(x) or x <= 0
    {
        return 0
    }

    return x > 1 ? 1 : x
}

func minF(a, b: f32)->f32 => a < b ? a : b

func maxF(a, b: f32)->f32 => a > b ? a : b

func clampF(x, low, high: f32)->f32 => x < low ? low : (x > high ? high : x)

func clampS(x, low, high: s32)->s32 => x < low ? low : (x > high ? high : x)

// Returns `a * (1 - t) + b * t`: two rounded products and one sum, in this order.
func mixF(a, b, t: f32)->f32 => Swag.mulAdd(a, 1 - t, b * t)

// Returns `log2(x)` for a finite positive `x`, within about 1e-7 absolute error.
//
// A non-positive, denormal or NaN input returns -1000 and an infinite one returns 1000: callers
// only use the result as a level of detail that is then clamped.
//
// The exponent is read from the bits; the mantissa `m` in `[sqrt(1/2), sqrt(2))` goes through
// `log2(m) = 2 / ln(2) * atanh(s)` with `s = (m - 1) / (m + 1)` and the series to `s^9`.
func log2F(x: f32)->f32
{
    let bits     = cast #bit (u32, x)
    let exponent = cast(s32, (bits >> 23) & 0xFF)
    if bits >= 0x80000000 or exponent == 0 or (exponent == 255 and (bits & 0x7FFFFF) != 0)
    {
        return -1000
    }

    if exponent == 255
    {
        return 1000
    }

    var e = exponent - 127
    var m = cast #bit (f32, (bits & 0x7FFFFF) | 0x3F800000)
    if m > 1.41421356237_f32
    {
        m *= 0.5
        e += 1
    }

    let s  = (m - 1) / (m + 1)
    let s2 = s * s
    var p  = 1.0_f32 / 9
    p = Swag.mulAdd(p, s2, 1.0_f32 / 7)
    p = Swag.mulAdd(p, s2, 1.0_f32 / 5)
    p = Swag.mulAdd(p, s2, 1.0_f32 / 3)
    p = Swag.mulAdd(p, s2, 1)
    return Swag.mulAdd(s * p, 2.88539008177793_f32, cast(f32, e))
}

// Returns `2^x`, saturating to zero below -126 and to the largest finite value above 127.
//
// The integer part scales by a power of two built from bits; the fraction goes through the
// Taylor series of `exp(f * ln(2))` to the eleventh degree.
func exp2F(x: f32)->f32
{
    if isNanF(x)
    {
        return 0
    }

    if x < -126
    {
        return 0
    }

    if x >= 128
    {
        return Swag.F32.Max
    }

    let n = floorS(x)
    let f = (x - cast(f32, n)) * 0.693147180559945_f32
    var p = 1.0_f32 / 39916800
    p = Swag.mulAdd(p, f, 1.0_f32 / 3628800)
    p = Swag.mulAdd(p, f, 1.0_f32 / 362880)
    p = Swag.mulAdd(p, f, 1.0_f32 / 40320)
    p = Swag.mulAdd(p, f, 1.0_f32 / 5040)
    p = Swag.mulAdd(p, f, 1.0_f32 / 720)
    p = Swag.mulAdd(p, f, 1.0_f32 / 120)
    p = Swag.mulAdd(p, f, 1.0_f32 / 24)
    p = Swag.mulAdd(p, f, 1.0_f32 / 6)
    p = Swag.mulAdd(p, f, 0.5)
    p = Swag.mulAdd(p, f, 1)
    p = Swag.mulAdd(p, f, 1)
    return p * cast #bit (f32, cast(u32, n + 127) << 23)
}
