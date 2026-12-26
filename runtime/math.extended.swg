#global #[Swag.StrictSafety, Swag.NeverLocks]

// The functions that keep the digits of a small argument, the cube root and the hypotenuse, with the constants and
// the steps of 'math.swg' and 'math.single.swg'. The compiler does not know them: they are ordinary functions of
// 'Swag'.

#global #[Swag.StrictFloat, Swag.Safety(.Overflow | .Math | .NaN, false)]

namespace __Math
{
    // The exact sum of two numbers.
    #[Swag.Inline]
    func addExactly(a, b: f64)->Pair
    {
        let sum  = a + b
        let back = sum - a
        return Pair{sum, (a - (sum - back)) + (b - back)}
    }

    // A positive normal number as 'value' * 2^(3 * n), with a value from 1 to 8.
    struct Cube
    {
        value:   f64
        inverse: f64     // 1 / cbrt(value), within 2^-41.
        scale:   u64     // The bits of 2^n.
    }

    // 2^(-j / 3), for the three exponents of a value.
    const RootSteps = [1.0_f64, 0.7937005259840998, 0.6299605249474366]

    #[Swag.Inline]
    func reduceCube(bits: u64)->Cube
    {
        // The offset, a multiple of three, makes the exponent of a subnormal number positive too. The product divides it
        // by three.
        let exponent = (bits + #wrap ((3072_u64 - 1023) << 52)) >> 52
        let third    = (exponent * 43691) >> 17
        let step     = exponent - 3 * third
        let mantissa = bits & 0x000F_FFFF_FFFF_FFFF
        let fraction = toFloat(mantissa | One)
        let value    = toFloat(mantissa | ((1023 + step) << 52))
        let square   = fraction * fraction
        let rough    = RootSteps[step] * fma(fma(Root4, square, fma(Root3, fraction, Root2)), square, fma(Root1, fraction, Root0))

        // One iteration of the third order.
        let error = fma(-value * rough, rough * rough, 1)
        return Cube{value, fma(rough * error, fma(error, 2 / 9.0_f64, 1 / 3.0_f64), rough), (third + 1023 - 1024) << 52}
    }

    // sqrt(x^2 + y^2) for x >= y >= 0 whose squares are normal, in two parts.
    #[Swag.Inline]
    func hypotPair(x, y: f64)->Pair
    {
        let xSquare = x * x
        let ySquare = y * y
        let sum     = xSquare + ySquare
        let low     = (xSquare - sum) + ySquare + fma(x, x, -xSquare) + fma(y, y, -ySquare)
        let root    = Swag.sqrt(sum)
        return Pair{root, (fma(-root, root, sum) + low) * 0.5 / root}
    }

    // The same for huge or tiny numbers: 'x' is the larger.
    #[Swag.NoInline]
    func hypotScaled(x, y: f64)->f64
    {
        const Up   = toFloat((1023_u64 + 600) << 52)
        const Down = toFloat((1023_u64 - 600) << 52)
        if x > 1
        {
            let pair = hypotPair(x * Down, y * Down)
            return (pair.high + pair.low) * Up
        }

        let pair = hypotPair(x * Up, y * Up)
        let main = pair.high + pair.low

        // A subnormal result: round it once, at its final precision, before the last multiplication.
        const Limit = toFloat((1023_u64 - 1022 + 600) << 52)
        if main < Limit
        {
            let shifted = Limit + pair.high
            return ((shifted + ((Limit - shifted) + pair.high + pair.low)) - Limit) * Down
        }

        return main * Down
    }
}

namespace Swag
{
    // Returns Euler's number raised to the power `x`, minus one, exact also for a small `x`.
    #[Swag.ConstExpr, Swag.NoInline]
    func expm1(x: f64)->f64
    {
        using __Math

        let size = toBits(x) & ~SignBit
        if size < 0x3FC8_0000_0000_0000
        {
            if size < 0x3C90_0000_0000_0000
            {
                return x
            }

            // x + x^2 / 2 with its rounding errors, then the rest.
            let square = x * x
            let fourth = square * square
            let half   = 0.5 * square
            let main   = x + half
            let first  = fma(fma(Growth3, x, Growth2), square, fma(Growth1, x, Growth0))
            let second = fma(fma(Growth7, x, Growth6), square, fma(Growth5, x, Growth4))
            let third  = fma(Growth9, x, Growth8)
            let tail   = fma(fma(third, fourth, second), fourth, first)
            return main + fma(x * square, tail, (x - main) + half + 0.5 * fma(x, x, -square))
        }

        // One is lost beyond, and infinities and NaN go there too.
        if not (Swag.abs(x) < 64)
        {
            return x < 0 ? -1 : Swag.exp(x)
        }

        let shifted   = fma(x, ExpInvStep, Rounder)
        let r         = reduceExp(x, shifted - Rounder)
        let index     = toBits(shifted)
        let entry     = 2 * (index & 127)
        let square    = r * r
        let quadratic = fma(fma(Exp3, r, Exp2), square, fma(Exp1, r, Exp0))
        let rest      = fma(square, quadratic, toFloat(ExpTable[entry]))
        let scale     = toFloat(ExpTable[entry + 1] + #wrap (index << 45))
        let main      = addExactly(scale, -1)
        return main.high + fma(scale, r, fma(scale, rest, main.low))
    }

    // Returns the natural logarithm of `1 + x`, exact also for a small `x`.
    #[Swag.ConstExpr, Swag.NoInline]
    func log1p(x: f64)->f64
    {
        using __Math

        // Two terms are enough below 2^-36, where the square of the rounding error of the sum would count.
        if (toBits(x) & ~SignBit) < 0x3DB0_0000_0000_0000
        {
            return fma(-0.5 * x, x, x)
        }

        if not (x > -1) or toBits(x) == Infinity
        {
            return x == -1 ? toFloat(Infinity | SignBit) : x < -1 ? invalid() : x + x
        }

        let sum   = addExactly(1, x)
        let value = logCorrected(sum.high, sum.low / sum.high)
        return value.high + value.low
    }

    // Returns the cube root of `x`, which has the sign of `x`.
    #[Swag.ConstExpr, Swag.NoInline]
    func cbrt(x: f64)->f64
    {
        using __Math

        let sign = toBits(x) & SignBit
        var bits = toBits(x) & ~SignBit
        if not isNormal(bits)
        {
            if not isPositiveFinite(bits)
            {
                return x + x
            }

            bits = normalizeBits(bits)
        }

        // One iteration of Newton on the root, whose cube keeps every rounding error.
        let cube     = reduceCube(bits)
        let square   = cube.inverse * cube.inverse
        let root     = cube.value * square
        let second   = root * root
        let third    = second * root
        let thirdLow = fma(second, root, -third) + fma(root, root, -second) * root
        let error    = (cube.value - third) - thirdLow
        return fma(error, square * (1 / 3.0_f64), root) * toFloat(cube.scale | sign)
    }

    // Returns the square root of `x * x + y * y`, without the overflow of a square.
    //
    // The result is infinite when one number is, even if the other is NaN.
    #[Swag.ConstExpr, Swag.NoInline]
    func hypot(x, y: f64)->f64
    {
        using __Math

        let xBits = toBits(x) & ~SignBit
        let yBits = toBits(y) & ~SignBit
        let high  = Swag.max(xBits, yBits)
        let low   = Swag.min(xBits, yBits)
        let large = toFloat(high)
        let small = toFloat(low)
        if high >= Infinity
        {
            return low == Infinity ? small : large + small
        }

        // The small number is lost, or zero.
        if high - low >= 55_u64 << 52 or low == 0
        {
            return large + small
        }

        // Both squares and their errors are normal numbers between these bounds.
        if high >= 0x5FE0_0000_0000_0000 or low < 0x2340_0000_0000_0000
        {
            return hypotScaled(large, small)
        }

        let pair = hypotPair(large, small)
        return pair.high + pair.low
    }

    // Returns Euler's number raised to the power `x`, minus one, exact also for a small `x`.
    #[Swag.ConstExpr, Swag.NoInline]
    func expm1(x: f32)->f32
    {
        using __Math

        let size  = toBits32(x) & ~SignBit32
        let value = cast(f64, x)
        if size < 0x3E80_0000
        {
            let square = value * value
            let first  = fma(fma(GrowthF3, value, GrowthF2), square, fma(GrowthF1, value, GrowthF0))
            let second = fma(GrowthF6, square, fma(GrowthF5, value, GrowthF4))
            return size < 0x3300_0000 ? x : single(fma(square, fma(second, square * square, first), value))
        }

        if not (Swag.abs(x) < 100)
        {
            return x < 0 ? -1 : Swag.exp(x)
        }

        return single(expSingle(value) - 1)
    }

    // Returns the natural logarithm of `1 + x`, exact also for a small `x`.
    #[Swag.ConstExpr, Swag.NoInline]
    func log1p(x: f32)->f32
    {
        using __Math

        // The sum of a smaller number and one would not be exact in an 'f64', and its square is lost.
        if (toBits32(x) & ~SignBit32) < 0x3300_0000
        {
            return x
        }

        if not (x > -1) or toBits32(x) == Infinity32
        {
            return x == -1 ? toFloat32(Infinity32 | SignBit32) : x < -1 ? invalid32() : x + x
        }

        return single(logDouble(1 + cast(f64, x)))
    }

    // Returns the cube root of `x`, which has the sign of `x`.
    #[Swag.ConstExpr, Swag.NoInline]
    func cbrt(x: f32)->f32
    {
        using __Math

        // Every other 'f32' is a normal 'f64'.
        let size = toBits32(x) & ~SignBit32
        if size == 0 or size >= Infinity32
        {
            return x + x
        }

        let bits = toBits(cast(f64, x))
        let cube = reduceCube(bits & ~SignBit)
        return single(cube.value * cube.inverse * cube.inverse * toFloat(cube.scale | (bits & SignBit)))
    }

    // Returns the square root of `x * x + y * y`, without the overflow of a square.
    //
    // The result is infinite when one number is, even if the other is NaN.
    #[Swag.ConstExpr, Swag.NoInline]
    func hypot(x, y: f32)->f32
    {
        using __Math

        let a      = cast(f64, x)
        let b      = cast(f64, y)
        let result = single(Swag.sqrt(fma(a, a, b * b)))
        if result != result and ((toBits32(x) & ~SignBit32) == Infinity32 or (toBits32(y) & ~SignBit32) == Infinity32)
        {
            return toFloat32(Infinity32)
        }

        return result
    }
}
