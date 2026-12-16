#global public
#global namespace Det
#global #[Swag.Safety(.All, false)]

internal const Pi:    f64 = 3.141592653589793
internal const PiLo:  f64 = 1.2246467991473532e-16
internal const PiBy4: f64 = 0.7853981633974483

// Coefficients (-1)^k / (2k+1) of the arctangent series atan(t) = t (1 + t^2 (A1 + A2 t^2 + ...)).
internal const AtanC1:  f64 = -0.3333333333333333
internal const AtanC2:  f64 = 0.2
internal const AtanC3:  f64 = -0.14285714285714285
internal const AtanC4:  f64 = 0.1111111111111111
internal const AtanC5:  f64 = -0.09090909090909091
internal const AtanC6:  f64 = 0.07692307692307693
internal const AtanC7:  f64 = -0.06666666666666667
internal const AtanC8:  f64 = 0.058823529411764705
internal const AtanC9:  f64 = -0.05263157894736842
internal const AtanC10: f64 = 0.047619047619047616
internal const AtanC11: f64 = -0.043478260869565216
internal const AtanC12: f64 = 0.04

// Returns the arctangent of `t` for `0 <= t <= 1`, to within a few binary64 ulp.
//
// The argument is halved twice with atan(t) = 2 atan(t / (1 + sqrt(1 + t^2))), which brings it
// below 0.2, where the series converges quickly.
internal func atanUnit(t: f64)->f64
{
    let t1 = t / (1.0 + Swag.sqrt(mad(t, t, 1.0)))
    let t2 = t1 / (1.0 + Swag.sqrt(mad(t1, t1, 1.0)))
    let z  = t2 * t2

    var p = AtanC12
    p = mad(p, z, AtanC11)
    p = mad(p, z, AtanC10)
    p = mad(p, z, AtanC9)
    p = mad(p, z, AtanC8)
    p = mad(p, z, AtanC7)
    p = mad(p, z, AtanC6)
    p = mad(p, z, AtanC5)
    p = mad(p, z, AtanC4)
    p = mad(p, z, AtanC3)
    p = mad(p, z, AtanC2)
    p = mad(p, z, AtanC1)
    p = mad(p, z, 1.0)
    return 4.0 * (t2 * p)
}

// Returns the angle in `[0, pi/2]` of the point `(x, y)`, where `x >= 0`, `y >= 0` and they are not both zero.
internal func atan2Quadrant(y, x: f64)->f64
{
    if y <= x
    {
        return atanUnit(y / x)
    }

    // The complement of the angle is the arctangent of the inverse ratio.
    return (Pio2 - atanUnit(x / y)) + Pio2Lo
}

// Returns the arc sine of `x`, in radians, in `[-pi/2, pi/2]`.
//
// An argument outside `[-1, 1]` gives NaN. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func asin(x: f32)->f32
{
    let b = bitsOf(x)
    let a = cast(f64, f32FromBits(b & AbsMask))
    if isNanBits(b) or (b & AbsMask) > 0x3F800000
    {
        return nan()
    }

    if (b & AbsMask) == 0
    {
        return x
    }

    // sqrt((1 - a)(1 + a)): both factors and their product are exact in binary64.
    let c = Swag.sqrt((1.0 - a) * (1.0 + a))
    let v = atan2Quadrant(a, c)
    return flipSign(cast(f32, v), (b & SignBit) != 0)
}

// Returns the arc cosine of `x`, in radians, in `[0, pi]`.
//
// An argument outside `[-1, 1]` gives NaN. `acos(1)` is exactly 0. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func acos(x: f32)->f32
{
    let b = bitsOf(x)
    if isNanBits(b) or (b & AbsMask) > 0x3F800000
    {
        return nan()
    }

    let a = cast(f64, f32FromBits(b & AbsMask))
    let s = Swag.sqrt((1.0 - a) * (1.0 + a))
    if (b & SignBit) == 0
    {
        return cast(f32, atan2Quadrant(s, a))
    }

    // acos(-a) = pi - acos(a)
    return cast(f32, (Pi - atan2Quadrant(s, a)) + PiLo)
}

// Returns the arc tangent of `x`, in radians, in `[-pi/2, pi/2]`.
//
// Infinities give plus or minus pi/2 and NaN gives NaN. A tiny argument returns itself.
// Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func atan(x: f32)->f32
{
    let b = bitsOf(x)
    if isNanBits(b)
    {
        return x
    }

    if (b & AbsMask) == 0
    {
        return x
    }

    let a = cast(f64, f32FromBits(b & AbsMask))
    var v = Pio2
    if (b & AbsMask) != InfBits
    {
        v = atan2Quadrant(a, 1.0)
    }

    return flipSign(cast(f32, v), (b & SignBit) != 0)
}

// Returns the angle of the point `(x, y)` from the positive x axis, in radians, in `[-pi, pi]`.
//
// The quadrant follows the signs of both arguments, as in the C library: `atan2(+0, +0)` is
// `+0`, `atan2(+0, -0)` is pi, `atan2(-0, -0)` is `-pi`, a zero `y` with a negative `x` gives plus
// or minus pi, and a zero `x` with a nonzero `y` gives plus or minus pi/2. Two infinities give
// plus or minus pi/4 or 3 pi/4; one infinite argument gives the limit. NaN in either argument
// gives NaN. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func atan2(y, x: f32)->f32
{
    let yb = bitsOf(y)
    let xb = bitsOf(x)
    if isNanBits(yb) or isNanBits(xb)
    {
        return nan()
    }

    let yNegative = (yb & SignBit) != 0
    let xNegative = (xb & SignBit) != 0
    let yMag      = yb & AbsMask
    let xMag      = xb & AbsMask
    var v: f64
    if yMag == 0
    {
        v = xNegative ? Pi : 0.0
    }
    else if xMag == 0
    {
        v = Pio2
    }
    else if yMag == InfBits and xMag == InfBits
    {
        v = xNegative ? 2.356194490192345 : PiBy4
    }
    else if yMag == InfBits
    {
        v = Pio2
    }
    else if xMag == InfBits
    {
        v = xNegative ? Pi : 0.0
    }
    else
    {
        let ay = cast(f64, f32FromBits(yMag))
        let ax = cast(f64, f32FromBits(xMag))
        v = atan2Quadrant(ay, ax)
        if xNegative
        {
            v = (Pi - v) + PiLo
        }
    }

    return flipSign(cast(f32, v), yNegative)
}
