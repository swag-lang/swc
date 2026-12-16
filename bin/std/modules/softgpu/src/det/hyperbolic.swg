#global public
#global namespace Det
#global #[Swag.Safety(.All, false)]

// Coefficients 1/(2k+1)! of sinh(a) = a + a z (S1 + S2 z + ...), z = a^2.
internal const SinhC1: f64 = 0.16666666666666666
internal const SinhC2: f64 = 0.008333333333333333
internal const SinhC3: f64 = 0.0001984126984126984
internal const SinhC4: f64 = 2.7557319223985893e-06
internal const SinhC5: f64 = 2.505210838544172e-08
internal const SinhC6: f64 = 1.6059043836821613e-10
internal const SinhC7: f64 = 7.647163731819816e-13
internal const SinhC8: f64 = 2.8114572543455206e-15

// Coefficients 1/(2k)! of cosh(a) = 1 + z (C1 + C2 z + ...), z = a^2.
internal const CoshC1: f64 = 0.5
internal const CoshC2: f64 = 0.041666666666666664
internal const CoshC3: f64 = 0.001388888888888889
internal const CoshC4: f64 = 2.48015873015873e-05
internal const CoshC5: f64 = 2.755731922398589e-07
internal const CoshC6: f64 = 2.08767569878681e-09
internal const CoshC7: f64 = 1.1470745597729725e-11
internal const CoshC8: f64 = 4.779477332387385e-14

// Returns sinh(a) for `0 <= a < 0.5` by its series.
internal func sinhSmall(a: f64)->f64
{
    let z = a * a
    var p = SinhC8
    p = mad(p, z, SinhC7)
    p = mad(p, z, SinhC6)
    p = mad(p, z, SinhC5)
    p = mad(p, z, SinhC4)
    p = mad(p, z, SinhC3)
    p = mad(p, z, SinhC2)
    p = mad(p, z, SinhC1)
    return mad(a * z, p, a)
}

// Returns cosh(a) for `0 <= a < 0.5` by its series.
internal func coshSmall(a: f64)->f64
{
    let z = a * a
    var p = CoshC8
    p = mad(p, z, CoshC7)
    p = mad(p, z, CoshC6)
    p = mad(p, z, CoshC5)
    p = mad(p, z, CoshC4)
    p = mad(p, z, CoshC3)
    p = mad(p, z, CoshC2)
    p = mad(p, z, CoshC1)
    return mad(z, p, 1.0)
}

// Returns the hyperbolic sine of `x`.
//
// The result overflows to infinity from about 89.4, and an argument of `+-0` or an infinity
// returns itself. Small arguments use a series, so the relative error stays small near zero.
// Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func sinh(x: f32)->f32
{
    let b = bitsOf(x)
    if (b & AbsMask) == 0 or (b & AbsMask) >= InfBits
    {
        return x
    }

    let a = cast(f64, f32FromBits(b & AbsMask))
    var v: f64
    if a < 0.5
    {
        v = sinhSmall(a)
    }
    else if a >= 100.0
    {
        return flipSign(inf(false), (b & SignBit) != 0)
    }
    else
    {
        let t = expF64(a)
        v = 0.5 * (t - 1.0 / t)
    }

    return flipSign(cast(f32, v), (b & SignBit) != 0)
}

// Returns the hyperbolic cosine of `x`.
//
// The result overflows to infinity from about 89.4. NaN gives NaN and an infinity gives
// plus infinity. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func cosh(x: f32)->f32
{
    let b = bitsOf(x)
    if isNanBits(b)
    {
        return x
    }

    if isInfBits(b)
    {
        return inf(false)
    }

    let a = cast(f64, f32FromBits(b & AbsMask))
    if a < 0.5
    {
        return cast(f32, coshSmall(a))
    }

    if a >= 100.0
    {
        return inf(false)
    }

    let t = expF64(a)
    return cast(f32, 0.5 * (t + 1.0 / t))
}

// Returns the hyperbolic tangent of `x`.
//
// The result is exactly plus or minus 1 from about 9 on, and an argument of `+-0` returns
// itself. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func tanh(x: f32)->f32
{
    let b = bitsOf(x)
    if (b & AbsMask) == 0 or isNanBits(b)
    {
        return x
    }

    let negative = (b & SignBit) != 0
    let a        = cast(f64, f32FromBits(b & AbsMask))
    if a >= 20.0
    {
        return flipSign(1.0, negative)
    }

    var v: f64
    if a < 0.5
    {
        v = sinhSmall(a) / coshSmall(a)
    }
    else
    {
        let e2 = expF64(2.0 * a)
        v = (e2 - 1.0) / (e2 + 1.0)
    }

    return flipSign(cast(f32, v), negative)
}

// Returns the inverse hyperbolic sine of `x`.
//
// An argument of `+-0` or an infinity returns itself. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func asinh(x: f32)->f32
{
    let b = bitsOf(x)
    if (b & AbsMask) == 0 or (b & AbsMask) >= InfBits
    {
        return x
    }

    // asinh(a) = log1p(a + a^2 / (1 + sqrt(1 + a^2))), which keeps the precision for tiny a.
    let a = cast(f64, f32FromBits(b & AbsMask))
    let u = a + (a * a) / (1.0 + Swag.sqrt(mad(a, a, 1.0)))
    return flipSign(cast(f32, log1pF64(u)), (b & SignBit) != 0)
}

// Returns the inverse hyperbolic cosine of `x`.
//
// An argument below 1 gives NaN, `acosh(1)` is exactly 0, and plus infinity returns itself.
// Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func acosh(x: f32)->f32
{
    let b = bitsOf(x)
    if isNanBits(b)
    {
        return x
    }

    if (b & SignBit) != 0 or b < 0x3F800000
    {
        return nan()
    }

    if b == InfBits
    {
        return x
    }

    // acosh(x) = log1p(t + sqrt(t (t + 2))) with t = x - 1, exact in binary64.
    let t = cast(f64, x) - 1.0
    return cast(f32, log1pF64(t + Swag.sqrt(t * (t + 2.0))))
}

// Returns the inverse hyperbolic tangent of `x`.
//
// An argument beyond `[-1, 1]` gives NaN, `atanh(+-1)` is infinity of that sign, and `+-0`
// returns itself. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func atanh(x: f32)->f32
{
    let b = bitsOf(x)
    if isNanBits(b) or (b & AbsMask) > 0x3F800000
    {
        return nan()
    }

    if (b & AbsMask) == 0
    {
        return x
    }

    let negative = (b & SignBit) != 0
    if (b & AbsMask) == 0x3F800000
    {
        return flipSign(inf(false), negative)
    }

    let a = cast(f64, f32FromBits(b & AbsMask))
    return flipSign(cast(f32, 0.5 * log1pF64(2.0 * a / (1.0 - a))), negative)
}
