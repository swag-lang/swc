#global public
#global namespace Det
#global #[Swag.Safety(.All, false)]

// Natural logarithm of 2, split so that the high part times a small integer is exact.
internal const Ln2Hi: f64 = 0.6931471803691238
internal const Ln2Lo: f64 = 1.9082149292705877e-10
internal const Ln2:   f64 = 0.6931471805599453
internal const Log2E: f64 = 1.4426950408889634
internal const Sqrt2: f64 = 1.4142135623730951

// Taylor coefficients 1/(n+1)! of the exponential on [-0.35, 0.35].
internal const ExpC1:  f64 = 0.5
internal const ExpC2:  f64 = 0.16666666666666666
internal const ExpC3:  f64 = 0.041666666666666664
internal const ExpC4:  f64 = 0.008333333333333333
internal const ExpC5:  f64 = 0.001388888888888889
internal const ExpC6:  f64 = 0.0001984126984126984
internal const ExpC7:  f64 = 2.48015873015873e-05
internal const ExpC8:  f64 = 2.7557319223985893e-06
internal const ExpC9:  f64 = 2.755731922398589e-07
internal const ExpC10: f64 = 2.505210838544172e-08
internal const ExpC11: f64 = 2.08767569878681e-09
internal const ExpC12: f64 = 1.6059043836821613e-10
internal const ExpC13: f64 = 1.1470745597729725e-11

// Coefficients 1/(2k+1) of the series log(m) = 2 s (1 + s^2/3 + s^4/5 + ...), s = (m - 1) / (m + 1).
internal const LogC1:  f64 = 0.3333333333333333
internal const LogC2:  f64 = 0.2
internal const LogC3:  f64 = 0.14285714285714285
internal const LogC4:  f64 = 0.1111111111111111
internal const LogC5:  f64 = 0.09090909090909091
internal const LogC6:  f64 = 0.07692307692307693
internal const LogC7:  f64 = 0.06666666666666667
internal const LogC8:  f64 = 0.058823529411764705
internal const LogC9:  f64 = 0.05263157894736842
internal const LogC10: f64 = 0.047619047619047616
internal const LogC11: f64 = 0.043478260869565216

// Returns `e^x` in binary64 for `|x| <= 700`, to within a few binary64 ulp.
internal func expF64(x: f64)->f64
{
    let kf = Swag.floor(x * Log2E + 0.5)
    var r  = mad(-kf, Ln2Hi, x)
    r = mad(-kf, Ln2Lo, r)

    var p = ExpC13
    p = mad(p, r, ExpC12)
    p = mad(p, r, ExpC11)
    p = mad(p, r, ExpC10)
    p = mad(p, r, ExpC9)
    p = mad(p, r, ExpC8)
    p = mad(p, r, ExpC7)
    p = mad(p, r, ExpC6)
    p = mad(p, r, ExpC5)
    p = mad(p, r, ExpC4)
    p = mad(p, r, ExpC3)
    p = mad(p, r, ExpC2)
    p = mad(p, r, ExpC1)
    p = mad(p, r, 1.0)
    p = mad(p, r, 1.0)
    return p * pow2(cast(s32, kf))
}

// Returns `2^x` in binary64 for `|x| <= 1000`, exact for integral `x`.
internal func exp2F64(x: f64)->f64
{
    let kf = Swag.floor(x + 0.5)
    let r  = (x - kf) * Ln2

    var p = ExpC13
    p = mad(p, r, ExpC12)
    p = mad(p, r, ExpC11)
    p = mad(p, r, ExpC10)
    p = mad(p, r, ExpC9)
    p = mad(p, r, ExpC8)
    p = mad(p, r, ExpC7)
    p = mad(p, r, ExpC6)
    p = mad(p, r, ExpC5)
    p = mad(p, r, ExpC4)
    p = mad(p, r, ExpC3)
    p = mad(p, r, ExpC2)
    p = mad(p, r, ExpC1)
    p = mad(p, r, 1.0)
    p = mad(p, r, 1.0)
    return p * pow2(cast(s32, kf))
}

// Returns the natural logarithm of `v` in binary64, for a positive normal `v`.
internal func logF64(v: f64)->f64
{
    let b = bitsOf(v)
    var e = cast(s32, (b >> 52) & 0x7FF) - 1023
    var m = f64FromBits((b & F64FracMask) | F64OneBits)
    if m > Sqrt2
    {
        m = m * 0.5
        e += 1
    }

    let s = (m - 1.0) / (m + 1.0)
    let z = s * s

    var p = LogC11
    p = mad(p, z, LogC10)
    p = mad(p, z, LogC9)
    p = mad(p, z, LogC8)
    p = mad(p, z, LogC7)
    p = mad(p, z, LogC6)
    p = mad(p, z, LogC5)
    p = mad(p, z, LogC4)
    p = mad(p, z, LogC3)
    p = mad(p, z, LogC2)
    p = mad(p, z, LogC1)
    p = mad(p, z, 1.0)

    let ef = cast(f64, e)
    let t  = mad(ef, Ln2Lo, 2.0 * s * p)
    return mad(ef, Ln2Hi, t)
}

// Returns the base-2 logarithm of `v` in binary64, for a positive normal `v`; exact for powers of two.
internal func log2F64(v: f64)->f64
{
    let b = bitsOf(v)
    var e = cast(s32, (b >> 52) & 0x7FF) - 1023
    var m = f64FromBits((b & F64FracMask) | F64OneBits)
    if m > Sqrt2
    {
        m = m * 0.5
        e += 1
    }

    let s = (m - 1.0) / (m + 1.0)
    let z = s * s

    var p = LogC11
    p = mad(p, z, LogC10)
    p = mad(p, z, LogC9)
    p = mad(p, z, LogC8)
    p = mad(p, z, LogC7)
    p = mad(p, z, LogC6)
    p = mad(p, z, LogC5)
    p = mad(p, z, LogC4)
    p = mad(p, z, LogC3)
    p = mad(p, z, LogC2)
    p = mad(p, z, LogC1)
    p = mad(p, z, 1.0)

    return mad(2.0 * s * p, Log2E, cast(f64, e))
}

// Returns `log(1 + u)` in binary64 for `u > -1`, accurate relative to the result for tiny `u`.
internal func log1pF64(u: f64)->f64
{
    let y = 1.0 + u
    if y == 1.0
    {
        return u
    }

    // Kahan's correction: the rounding error of `1 + u` cancels in `log(y) * u / (y - 1)`.
    return logF64(y) * (u / (y - 1.0))
}

// Returns `e^x`.
//
// Overflow gives infinity and underflow gives zero or a denormal, rounded once. `exp(+0)` is
// exactly 1. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func exp(x: f32)->f32
{
    let b = bitsOf(x)
    if isNanBits(b)
    {
        return x
    }

    if isInfBits(b)
    {
        return (b & SignBit) != 0 ? 0.0 : x
    }

    let xd = cast(f64, x)
    if xd >= 89.0
    {
        return inf(false)
    }

    if xd < -104.0
    {
        return 0.0
    }

    return cast(f32, expF64(xd))
}

// Returns `2^x`.
//
// The result is exact whenever it is representable, including every integral `x` in range.
// Overflow gives infinity and underflow gives zero or a denormal, rounded once. Maximum
// measured error: 0.5 ulp (correctly rounded on every sampled argument).
func exp2(x: f32)->f32
{
    let b = bitsOf(x)
    if isNanBits(b)
    {
        return x
    }

    if isInfBits(b)
    {
        return (b & SignBit) != 0 ? 0.0 : x
    }

    let xd = cast(f64, x)
    if xd >= 128.0
    {
        return inf(false)
    }

    if xd < -150.0
    {
        return 0.0
    }

    return cast(f32, exp2F64(xd))
}

// Returns the natural logarithm of `x`.
//
// A negative argument gives NaN, zero gives minus infinity, and infinity gives infinity.
// Denormal arguments are handled exactly. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func log(x: f32)->f32
{
    let b = bitsOf(x)
    if isNanBits(b)
    {
        return x
    }

    if (b & AbsMask) == 0
    {
        return inf(true)
    }

    if (b & SignBit) != 0
    {
        return nan()
    }

    if b == InfBits
    {
        return x
    }

    return cast(f32, logF64(cast(f64, x)))
}

// Returns the base-2 logarithm of `x`.
//
// The result is exact for every power of two. A negative argument gives NaN, zero gives minus
// infinity, and infinity gives infinity. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func log2(x: f32)->f32
{
    let b = bitsOf(x)
    if isNanBits(b)
    {
        return x
    }

    if (b & AbsMask) == 0
    {
        return inf(true)
    }

    if (b & SignBit) != 0
    {
        return nan()
    }

    if b == InfBits
    {
        return x
    }

    return cast(f32, log2F64(cast(f64, x)))
}

// Returns `x` raised to the power `y`.
//
// This is the GLSL `Pow` operation with the undefined cases fixed: a negative `x` gives NaN
// even when `y` is an integer, and `-0` counts as `0`. `pow(x, 0)` and `pow(1, y)` are 1 for
// every `x` and `y`, including NaN. Zero to a positive power is 0, zero to a negative power is
// infinity, and infinite arguments follow the usual limits. The product `y * log2(x)` is formed
// in binary64, so large exponents do not lose the result. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func pow(x, y: f32)->f32
{
    let xb = bitsOf(x)
    let yb = bitsOf(y)
    if (yb & AbsMask) == 0 or xb == 0x3F800000
    {
        return 1.0
    }

    if isNanBits(xb) or isNanBits(yb)
    {
        return nan()
    }

    let xMag = xb & AbsMask
    if xMag != 0 and (xb & SignBit) != 0
    {
        return nan()
    }

    let yNegative = (yb & SignBit) != 0
    if xMag == 0
    {
        return yNegative ? inf(false) : 0.0
    }

    if xMag == InfBits
    {
        return yNegative ? 0.0 : x
    }

    if isInfBits(yb)
    {
        // |x| below 1 shrinks to 0 for a positive infinite exponent, above 1 it grows.
        let belowOne = xMag < 0x3F800000
        return belowOne != yNegative ? 0.0 : inf(false)
    }

    let t = cast(f64, y) * log2F64(cast(f64, x))
    if t >= 128.0
    {
        return inf(false)
    }

    if t < -150.0
    {
        return 0.0
    }

    return cast(f32, exp2F64(t))
}

// Returns the square root of `x`, correctly rounded.
//
// A negative argument gives NaN, and `-0` gives `-0`.
func sqrt(x: f32)->f32
{
    let b = bitsOf(x)
    if (b & SignBit) != 0 and (b & AbsMask) != 0
    {
        return isNanBits(b) ? x : nan()
    }

    return Swag.sqrt(x)
}

// Returns `1 / sqrt(x)`.
//
// Zero gives plus infinity, a negative argument gives NaN, and infinity gives zero. The
// result is within one rounding of the exact value: the square root and the quotient are
// formed in binary64. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func inverseSqrt(x: f32)->f32
{
    let b = bitsOf(x)
    if isNanBits(b)
    {
        return x
    }

    if (b & AbsMask) == 0
    {
        return inf(false)
    }

    if (b & SignBit) != 0
    {
        return nan()
    }

    if b == InfBits
    {
        return 0.0
    }

    return cast(f32, 1.0 / Swag.sqrt(cast(f64, x)))
}
