#global #[Swag.StrictSafety, Swag.NeverLocks]

// The inverse hyperbolic functions, with the constants and the steps of 'math.swg' and 'math.single.swg'. The
// compiler does not know them: they are ordinary functions of 'Swag'.

#global namespace Swag
#global #[Swag.StrictFloat, Swag.Safety(.Overflow | .Math | .NaN, false)]

// Returns the inverse hyperbolic sine of `x`.
#[Swag.ConstExpr, Swag.NoInline]
func asinh(x: f64)->f64
{
    using __Math

    let bits = toBits(x)
    let size = bits & ~SignBit
    if size < 0x3FD0_0000_0000_0000
    {
        if size < 0x3E40_0000_0000_0000
        {
            return x
        }

        let square = x * x
        let fourth = square * square
        let first  = fma(fma(Asinh4, square, Asinh3), fourth, fma(Asinh2, square, Asinh1))
        let second = fma(fma(Asinh8, square, Asinh7), fourth, fma(Asinh6, square, Asinh5))
        return addExactCube(x, square, Asinh0, fma(second, fourth * fourth, first) * square)
    }

    if size >= Infinity
    {
        return x + x
    }

    if size >= LargeAngle
    {
        return withSign(logOfDouble(size), bits & SignBit)
    }

    let value = logOfRoot(toFloat(size), 1)
    return withSign(value.high + value.low, bits & SignBit)
}

// Returns the inverse hyperbolic cosine of `x`, for `x` greater than or equal to one.
#[Swag.ConstExpr, Swag.NoInline]
func acosh(x: f64)->f64
{
    using __Math

    if not (x > 1)
    {
        return x == 1 ? 0 : x != x ? x + x : invalid()
    }

    let bits = toBits(x)
    if bits >= LargeAngle
    {
        return bits == Infinity ? x : logOfDouble(bits)
    }

    let value = logOfRoot(x, -1)
    return value.high + value.low
}

// Returns the inverse hyperbolic tangent of `x`, for `x` in [-1, 1].
#[Swag.ConstExpr, Swag.NoInline]
func atanh(x: f64)->f64
{
    using __Math

    let bits = toBits(x)
    let size = bits & ~SignBit
    if size < 0x3FD0_0000_0000_0000
    {
        if size < 0x3E40_0000_0000_0000
        {
            return x
        }

        let square = x * x
        let fourth = square * square
        let first  = fma(fma(Atanh4, square, Atanh3), fourth, fma(Atanh2, square, Atanh1))
        let second = fma(fma(Atanh8, square, Atanh7), fourth, fma(Atanh6, square, Atanh5))
        let eighth = fourth * fourth
        return addExactCube(x, square, Atanh0, fma(fma(Atanh9, eighth, second), eighth, first) * square)
    }

    if size >= One
    {
        return size == One ? toFloat(Infinity | (bits & SignBit)) : size > Infinity ? x + x : invalid()
    }

    // Half the logarithm of (1 + x) / (1 - x), with the rounding errors of both sums and of the division.
    let value     = toFloat(size)
    let above     = 1 + value
    let below     = 1 - value
    let inverse   = 1 / below
    let quotient  = above * inverse
    let remainder = fma(-quotient, below, above) + fma(-quotient, (1 - below) - value, (1 - above) + value)
    let double    = logCorrected(quotient, remainder / above)
    return withSign(0.5 * (double.high + double.low), bits & SignBit)
}

// Returns the inverse hyperbolic sine of `x`.
#[Swag.ConstExpr, Swag.NoInline]
func asinh(x: f32)->f32
{
    using __Math

    let bits  = toBits32(x)
    let size  = bits & ~SignBit32
    let value = cast(f64, toFloat32(size))
    if size < 0x3E80_0000
    {
        let square = value * value
        let cubic  = fma(fma(AsinhF4, square, AsinhF3), square * square, fma(AsinhF2, square, AsinhF1))
        return size < 0x3980_0000 ? x : withSign32(single(fma(value * square, fma(cubic, square, AsinhF0), value)), bits & SignBit32)
    }

    if size >= Infinity32
    {
        return x + x
    }

    return withSign32(single(logDouble(value + Swag.sqrt(fma(value, value, 1)))), bits & SignBit32)
}

// Returns the inverse hyperbolic cosine of `x`, for `x` greater than or equal to one.
#[Swag.ConstExpr, Swag.NoInline]
func acosh(x: f32)->f32
{
    using __Math

    if not (x >= 1)
    {
        return x != x ? x + x : invalid32()
    }

    let value = cast(f64, x)
    return toBits32(x) == Infinity32 ? x : single(logDouble(value + Swag.sqrt(fma(value, value, -1))))
}

// Returns the inverse hyperbolic tangent of `x`, for `x` in [-1, 1].
#[Swag.ConstExpr, Swag.NoInline]
func atanh(x: f32)->f32
{
    using __Math

    let bits  = toBits32(x)
    let size  = bits & ~SignBit32
    let value = cast(f64, toFloat32(size))
    if size < 0x3E80_0000
    {
        let square = value * value
        let cubic  = fma(fma(AtanhF4, square, AtanhF3), square * square, fma(AtanhF2, square, AtanhF1))
        return size < 0x3980_0000 ? x : withSign32(single(fma(value * square, fma(cubic, square, AtanhF0), value)), bits & SignBit32)
    }

    if size >= 0x3F80_0000
    {
        return size == 0x3F80_0000 ? toFloat32(Infinity32 | (bits & SignBit32)) : size > Infinity32 ? x + x : invalid32()
    }

    return withSign32(single(0.5 * logDouble((1 + value) / (1 - value))), bits & SignBit32)
}
