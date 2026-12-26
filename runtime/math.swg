#global #[Swag.StrictSafety, Swag.NeverLocks]

// The transcendental functions of 'Swag', from 'Swag.sin' to 'Swag.pow'.
//
// They are computed here, and not by the C library of the platform, so that a result has the same bits on every
// host, in every build configuration and at compile time. 'Swag.StrictFloat' keeps the optimizer from changing
// a rounding, 'Swag.fusedMulAdd' fuses where the algorithm says so, and 'Swag.NoInline' keeps the policy of
// this file when the caller has another one.
//
// An 'f64' result is within 0.52 units in the last place, and an 'f32' result, computed with 'f64' operations,
// within 0.501. The usual scheme is followed everywhere: reduce the argument with a table or a multiple of a
// constant, evaluate a short minimax polynomial, and add the small parts before the large one so that a single
// rounding matters. The constants come from 'math.tables.swg', which tools/std/math/generate-tables.py writes.

#global #[Swag.StrictFloat, Swag.Safety(.Overflow | .Math | .NaN, false)]

namespace __Math
{
    // An unevaluated sum whose second part is small.
    struct Pair
    {
        high: f64
        low:  f64
    }

    // What is left of an angle after 'step' steps of pi / 128 around the circle, in two parts.
    struct Angle
    {
        high: f64
        low:  f64
        step: u64
    }

    const SignBit   = 0x8000_0000_0000_0000_u64
    const Infinity  = 0x7FF0_0000_0000_0000_u64
    const One       = 0x3FF0_0000_0000_0000_u64
    const SignBit32 = 0x8000_0000_u32

    // Adding this number rounds to an integer, left in the low bits of the sum.
    const Rounder = 6755399441055744.0_f64

    #[Swag.Inline]
    func toBits(value: f64)->u64 => cast #bit (u64, value)

    #[Swag.Inline]
    func toFloat(value: u64)->f64 => cast #bit (f64, value)

    // The value with the sign bit added: a product, as the result of a computation is slow to reach the integer
    // registers and to come back.
    #[Swag.Inline]
    func withSign(value: f64, sign: u64)->f64 => value * toFloat(One | sign)

    #[Swag.Inline]
    func toBits32(value: f32)->u32 => cast #bit (u32, value)

    #[Swag.Inline]
    func toFloat32(value: u32)->f32 => cast #bit (f32, value)

    #[Swag.Inline]
    func fma(a, b, c: f64)->f64 => Swag.fusedMulAdd(a, b, c)

    #[Swag.Inline]
    func invalid()->f64 => toFloat(0x7FF8_0000_0000_0000)

    // TRIGONOMETRY

    // Removes the closest multiple of pi / 128 from a number below 2^28.
    //
    // The first product and subtraction are exact together. The second multiple is subtracted with its rounding
    // error, and the third covers the arguments closest to a multiple of pi / 2.
    #[Swag.Inline]
    func reduceSmall(x: f64)->Angle
    {
        let shifted = fma(x, AngleInvStep, Rounder)
        let count   = shifted - Rounder
        let first   = fma(-count, AngleStep1, x)
        let second  = count * AngleStep2
        let error   = fma(count, AngleStep2, -second)
        let high    = first - second
        let back    = high - first
        let low     = (first - (high - back)) - (second + back) - error - count * AngleStep3
        return Angle{high, low, toBits(shifted)}
    }

    // The same for any finite number of at least 2^28.
    //
    // The number is an integer times a power of two: only the bits of 2 / pi that give the quotient modulo four
    // and enough of its fraction are multiplied by it.
    func reduceLarge(x: f64)->Angle
    {
        let bits     = toBits(x)
        let mantissa = (bits & 0x000F_FFFF_FFFF_FFFF) | 0x0010_0000_0000_0000
        let position = ((bits >> 52) & 0x7FF) - 1075 + 62
        let word     = position / 64
        let shift    = position % 64

        func window(index, shift: u64)->u64
        {
            let first = TwoOverPiBits[index] << cast(u32, shift)
            return shift ? first | (TwoOverPiBits[index + 1] >> cast(u32, 64 - shift)) : first
        }

        var carry, middleHigh: u64
        discard Swag.mulWide(mantissa, window(word + 2, shift), ref carry)
        let middle = Swag.mulWide(mantissa, window(word + 1, shift), carry, 0, ref middleHigh)
        let top    = (mantissa * #wrap window(word, shift)) + #wrap middleHigh

        // The two top bits count the quarters; the rest is a fraction, made signed to be the closest one.
        var quarter  = top >> 62
        var high     = (top << 2) | (middle >> 62)
        var low      = middle << 2
        let negative = (high >> 63) != 0
        if negative
        {
            quarter += 1
            low     = 0_u64 - #wrap low
            high    = ~high + #wrap (low == 0 ? 1_u64 : 0_u64)
        }

        let zeros = cast(u32, Swag.leadingZeros(high))
        if zeros
        {
            high = (high << zeros) | (low >> (64 - zeros))
            low  <<= zeros
        }

        // Scale the 53 first bits, and the 53 that follow, by the weight of the leading one.
        let scale        = toFloat((1023_u64 - 64 - zeros) << 52)
        let fractionHigh = cast(f64, high & 0xFFFF_FFFF_FFFF_F800) * scale
        let fractionLow  = cast(f64, ((high & 0x7FF) << 42) | (low >> 22)) * scale * toFloat((1023_u64 - 42) << 52)
        let angle        = fractionHigh * HalfPi1
        let rest         = fma(fractionHigh, HalfPi1, -angle) + fma(fractionHigh, HalfPi2, fractionLow * HalfPi1)
        let opposite     = negative != (bits >= SignBit)
        let near         = opposite ? -angle : angle
        let shifted      = fma(near, AngleInvStep, Rounder)
        let count        = shifted - Rounder
        let turned       = (bits >= SignBit ? 0_u64 - #wrap quarter : quarter) * #wrap 64
        let left         = normalize(fma(-count, AngleStep1, near), fma(-count, AngleStep2, opposite ? -rest : rest))
        return Angle{left.high, left.low, toBits(shifted) + #wrap turned}
    }

    // Numbers below 2^28, for 'reduceSmall'.
    const LargeAngle = 0x41B0_0000_0000_0000_u64

    // The sine and the cosine of the part of an angle within a step.
    struct Fraction
    {
        cube: f64     // sin(high + low) - high
        fall: f64     // cos(high) - 1
    }

    #[Swag.Inline]
    func fractionOf(angle: Angle)->Fraction
    {
        let square = angle.high * angle.high
        let sine   = fma(fma(Sin2, square, Sin1), square, Sin0)
        let cosine = fma(fma(Cos2, square, Cos1), square, Cos0)
        return Fraction{fma(angle.high * square, sine, angle.low), square * cosine}
    }

    // The sine of an angle 'turn' steps further, from the addition formula. The product that counts most keeps
    // its rounding error.
    #[Swag.Inline]
    func sinPair(angle: Angle, fraction: Fraction, turn: u64)->Pair
    {
        let index  = angle.step + #wrap turn
        let entry  = 2 * (index & 255)
        let mirror = 2 * ((index + #wrap 64) & 255)
        let sine   = SinTable[entry]
        let cosine = SinTable[mirror]
        let high   = fma(cosine, angle.high, sine)
        let main   = fma(cosine, angle.high, sine - high)
        let table  = fma(SinTable[mirror + 1], angle.high, SinTable[entry + 1])
        return Pair{high, main + fma(sine, fraction.fall, fma(cosine, fraction.cube, table))}
    }

    #[Swag.Inline]
    func sinTurned(angle: Angle, turn: u64)->f64
    {
        let sine = sinPair(angle, fractionOf(angle), turn)
        return sine.high + sine.low
    }

    #[Swag.Inline]
    func tanTurned(angle: Angle)->f64
    {
        let fraction = fractionOf(angle)
        let sine     = sinPair(angle, fraction, 0)
        let cosine   = sinPair(angle, fraction, 64)

        // The second parts are too large for 'dividePairs', and the quotient of the sums has a small remainder.
        let inverse   = 1 / (cosine.high + cosine.low)
        let quotient  = (sine.high + sine.low) * inverse
        let remainder = fma(-quotient, cosine.high, sine.high) + fma(-quotient, cosine.low, sine.low)
        return fma(remainder, inverse, quotient)
    }

    // The uncommon arguments of the trigonometric functions: the common ones then need no memory for the angle.
    #[Swag.NoInline]
    func sinLarge(x: f64, turn: u64)->f64 => sinTurned(reduceLarge(x), turn)

    #[Swag.NoInline]
    func tanLarge(x: f64)->f64 => tanTurned(reduceLarge(x))

    // x + x^3 * (first + tail), for the 'x + low' whose square is 'square + squareError'. The cube and its first
    // coefficient count most: they keep their rounding errors.
    #[Swag.Inline]
    func addCube(x, low, square, squareError, first, tail: f64)->Pair
    {
        let cube  = x * square
        let error = fma(x, square, -cube) + fma(x, squareError, low * square)
        let high  = fma(first, cube, x)
        return Pair{high, fma(first, cube, x - high) + fma(cube, tail, fma(first, error, low))}
    }

    // The same sum for an exact number, rounded.
    #[Swag.Inline]
    func addExactCube(x, square, first, tail: f64)->f64
    {
        let sum = addCube(x, 0, square, fma(x, x, -square), first, tail)
        return sum.high + sum.low
    }

    // The arcsine of 'x + low' whose square is 'square + squareError', up to 1 / 2.
    #[Swag.Inline]
    func asinPair(x, low, square, squareError: f64)->Pair
    {
        let fourth = square * square
        let eighth = fourth * fourth
        let first  = fma(fma(Asin4, square, Asin3), fourth, fma(Asin2, square, Asin1))
        let second = fma(fma(Asin8, square, Asin7), fourth, fma(Asin6, square, Asin5))
        let third  = fma(fma(Asin13, fourth, fma(Asin12, square, Asin11)), fourth, fma(Asin10, square, Asin9))
        return addCube(x, low, square, squareError, Asin0, fma(fma(third, eighth, second), eighth, first) * square)
    }

    // asin(sqrt(square)) for a number up to 1 / 4, with the error of the root.
    #[Swag.Inline]
    func asinOfRoot(square: f64)->Pair
    {
        let root = Swag.sqrt(square)
        return asinPair(root, fma(-root, root, square) * 0.5 / root, square, 0)
    }

    // The same sum with a second part below half a unit in the last place of the first.
    #[Swag.Inline]
    func normalize(high, low: f64)->Pair
    {
        let sum = high + low
        return Pair{sum, (high - sum) + low}
    }

    // base - 2 * asin, where the base is a multiple of pi / 2 in two parts.
    #[Swag.Inline]
    func subtractTwice(base, baseLow: f64, angle: Pair)->f64
    {
        let double = 2 * angle.high
        let main   = base - double
        return main + (((base - main) - double) + (baseLow - 2 * angle.low))
    }

    // The part of atan(x) after x, for a number up to 1 / 16.
    #[Swag.Inline]
    func atanRest(x: f64)->f64
    {
        let square = x * x
        let fourth = square * square
        let tail   = fma(fma(Atan5, square, Atan4), fourth, fma(Atan3, square, Atan2))
        return x * square * fma(tail, fourth, fma(Atan1, square, Atan0))
    }

    // base + atan((numerator + numeratorLow) / (denominator + denominatorLow)), where the quotient is up to 1 / 16
    // and the smaller part. It keeps the rounding error of the division.
    #[Swag.Inline]
    func addAtan(base, baseLow: f64, numerator, denominator: Pair)->Pair
    {
        let inverse   = 1 / denominator.high
        let quotient  = numerator.high * inverse
        let remainder = fma(-quotient, denominator.high, numerator.high) + fma(-quotient, denominator.low, numerator.low)
        let high      = base + quotient
        let low       = (base - high) + quotient
        return Pair{high, low + (fma(remainder, inverse, baseLow) + atanRest(quotient))}
    }

    // Index in 'AtanTable' of the interval of a number from 1 / 16 to 16.
    #[Swag.Inline]
    func atanInterval(size: u64)->u64 => ((size >> 49) - (0x3FB0_0000_0000_0000_u64 >> 49)) * 3

    // LOGARITHMS

    // The logarithm of a positive finite number before its series: ln(x) = high + low + ln(1 + r).
    //
    // x is z * 2^k, and the table gives an inverse of z short enough for r to be exact. That inverse is one
    // around 1, so nothing cancels there.
    struct Reduced
    {
        high: f64
        low:  f64
        r:    f64
    }

    #[Swag.Inline]
    func reduceLog(bits: u64)->Reduced
    {
        let offset   = bits - #wrap 0x3FE6_9555_0000_0000
        let interval = ((offset >> 45) & 127) * 3
        let reduced  = toFloat(bits - #wrap (offset & 0xFFF0_0000_0000_0000))
        let count    = cast(f64, cast #bit (s64, offset) >> 52)
        let high     = fma(count, Ln2High, LogTable[interval + 1])
        let low      = fma(count, Ln2Low, LogTable[interval + 2])
        return Reduced{high, low, fma(reduced, LogTable[interval], -1)}
    }

    // (ln(1 + r) - r + r^2 / 2) / r^3.
    #[Swag.Inline]
    func logCubic(r, square: f64)->f64
    {
        let tail = fma(fma(Log5, r, Log4), square, fma(Log3, r, Log2))
        return fma(tail, square, fma(Log1, r, Log0))
    }

    // ln(x) with about 60 bits, for the logarithms.
    #[Swag.Inline]
    func logPair(bits: u64)->Pair => logSeries(reduceLog(bits))

    // ln(x * (1 + rest)) for a rest around a rounding error, with the same precision.
    #[Swag.Inline]
    func logCorrected(x, rest: f64)->Pair
    {
        var part = reduceLog(toBits(x))
        part.low += rest
        return logSeries(part)
    }

    #[Swag.Inline]
    func logSeries(part: Reduced)->Pair
    {
        let r      = part.r
        let square = r * r
        let high   = part.high + r
        let low    = (part.high - high) + r + part.low
        return Pair{high, fma(square, fma(r, logCubic(r, square), -0.5), low)}
    }

    // ln(x) with about 68 bits, for the powers: r - r^2 / 2 keeps every rounding error.
    #[Swag.Inline]
    func logPrecise(bits: u64)->Pair
    {
        let part      = reduceLog(bits)
        let r         = part.r
        let square    = r * r
        let half      = -0.5 * r
        let sum       = part.high + r
        let quadratic = half * r
        let high      = sum + quadratic
        let low       = (sum - high) + quadratic + fma(half, r, -quadratic)
        return Pair{high, fma(r * square, logCubic(r, square), (part.high - sum) + r + part.low + low)}
    }

    // ln(x + sqrt(x^2 + one)) for a number from 1 / 4 to 2^28, where 'one' is 1 or -1: the inverse hyperbolic sine and
    // cosine. The sum under the root is normalized, as nothing but the error of the square may be left of it.
    #[Swag.Inline]
    func logOfRoot(x, one: f64)->Pair
    {
        let square    = x * x
        let sum       = square + one
        let back      = sum - square
        let under     = normalize(sum, (square - (sum - back)) + (one - back) + fma(x, x, -square))
        let root      = Swag.sqrt(under.high)
        let rootError = fma(-root, root, under.high) + under.low
        let total     = x + root
        let totalBack = total - x
        let lost      = (x - (total - totalBack)) + (root - totalBack)

        // One division for the error of the root, half of 'rootError / root', and for the relative error of the total.
        return logCorrected(total, fma(lost, root, 0.5 * rootError) / (root * total))
    }

    // ln(2 * x), which both functions are above 2^28.
    #[Swag.Inline]
    func logOfDouble(bits: u64)->f64
    {
        let value = logPair(bits + #wrap (1_u64 << 52))
        return value.high + value.low
    }

    // What a logarithm returns for a number that is not positive and finite.
    func logSpecial(x: f64)->f64
    {
        let bits = toBits(x)
        if (bits & ~SignBit) == 0
        {
            return toFloat(Infinity | SignBit)
        }

        return bits == Infinity or (bits & ~SignBit) > Infinity ? x + x : invalid()
    }

    // The bits of the smallest normal number: below it, the exponent has to be found first.
    const Normal = 0x0010_0000_0000_0000_u64

    // One comparison leaves the common numbers alone: normal, positive and finite.
    #[Swag.Inline]
    func isNormal(bits: u64)->bool => bits - #wrap Normal < Infinity - Normal

    #[Swag.Inline]
    func isPositiveFinite(bits: u64)->bool => bits - #wrap 1 < Infinity - 1

    // The bits of a positive subnormal number as if its exponent had no limit.
    #[Swag.Inline]
    func normalizeBits(bits: u64)->u64 => toBits(toFloat(bits) * 4503599627370496) - #wrap (52_u64 << 52)

    // The product of a pair and a constant in two parts, rounded once.
    #[Swag.Inline]
    func scalePair(value: Pair, factor, factorLow: f64)->f64
    {
        let product = value.high * factor
        let error   = fma(value.high, factor, -product)
        return product + fma(value.low, factor, fma(value.high, factorLow, error))
    }

    // EXPONENTIALS

    // scale * (1 + rest) where the scale, given by its bits, is out of the range of an exponent.
    func scaleSpecial(scaleBits: u64, rest: f64, count: u64)->f64
    {
        if not (count & SignBit)
        {
            let scale = toFloat(scaleBits - #wrap (1000_u64 << 52))
            return fma(scale, rest, scale) * toFloat((1023_u64 + 1000) << 52)
        }

        // A subnormal result: round it once, at its final precision, before the last multiplication.
        let scale  = toFloat(scaleBits + #wrap (1022_u64 << 52))
        var result = fma(scale, rest, scale)
        if result < 1
        {
            let low     = (scale - result) + scale * rest
            let shifted = 1 + result
            let error   = (1 - shifted) + result + low
            result = (shifted + error) - 1
        }

        return result * toFloat(1_u64 << 52)
    }

    // What is left of a number below 800 after 'count' steps of ln(2) / 128.
    #[Swag.Inline]
    func reduceExp(x, count: f64)->f64 => fma(count, -ExpStepLow, fma(count, -ExpStep, x))

    // exp(x) from the remainder 'r' of its reduction, whose count is still shifted.
    #[Swag.Inline]
    func expReduced(x, r, shifted: f64)->f64
    {
        let index     = toBits(shifted)
        let entry     = 2 * (index & 127)
        let square    = r * r
        let quadratic = fma(fma(Exp3, r, Exp2), square, fma(Exp1, r, Exp0))
        let rest      = fma(square, quadratic, toFloat(ExpTable[entry]) + r)
        let scaleBits = ExpTable[entry + 1] + #wrap (index << 45)
        if (toBits(x) & ~SignBit) >= 0x4086_1800_0000_0000
        {
            return scaleSpecial(scaleBits, rest, cast #bit (u64, shifted - Rounder))
        }

        let scale = toFloat(scaleBits)
        return fma(scale, rest, scale)
    }

    // Whether 'bits' is an integer: 0 for a fraction, 1 for an odd integer, 2 for an even one.
    func parity(bits: u64)->u32
    {
        let exponent = (bits >> 52) & 0x7FF
        if exponent < 1023
        {
            return 0
        }

        if exponent > 1023 + 52
        {
            return 2
        }

        let unit = 1_u64 << cast(u32, 1023 + 52 - exponent)
        if bits & (unit - 1)
        {
            return 0
        }

        return bits & unit ? 1 : 2
    }

    // The results of pow that do not come from a logarithm: zeros, infinities and NaN, on one side or the other.
    func powSpecial(x, y: f64)->f64
    {
        let xBits = toBits(x)
        let yBits = toBits(y)
        let xSize = xBits & ~SignBit
        let ySize = yBits & ~SignBit
        if ySize == 0 or xBits == One
        {
            return 1
        }

        if xSize > Infinity or ySize > Infinity
        {
            return x + y
        }

        if ySize == Infinity
        {
            if xSize == One
            {
                return 1
            }

            return (xSize > One) == (yBits < SignBit) ? toFloat(Infinity) : 0
        }

        // x is a zero or an infinity.
        let grows = (xSize == Infinity) == (yBits < SignBit)
        let sign  = xBits >= SignBit and parity(yBits) == 1 ? SignBit : 0_u64
        return toFloat((grows ? Infinity : 0_u64) | sign)
    }

    // HYPERBOLIC FUNCTIONS

    // exp(x) / 2 and exp(-x) / 2, for x from 0 to 40.
    struct Exponentials
    {
        grow:       f64
        growRest:   f64
        shrink:     f64
        shrinkRest: f64
    }

    #[Swag.Inline]
    func expBoth(x: f64)->Exponentials
    {
        let shifted    = fma(x, ExpInvStep, Rounder)
        let count      = shifted - Rounder
        let r          = fma(count, -ExpStepLow, fma(count, -ExpStep, x))
        let index      = toBits(shifted)
        let opposite   = 0_u64 - #wrap index
        let square     = r * r
        let even       = fma(Exp2, square, Exp0)
        let odd        = r * fma(Exp3, square, Exp1)
        let entry      = 2 * (index & 127)
        let mirror     = 2 * (opposite & 127)
        let grow       = toFloat(ExpTable[entry + 1] + #wrap (index << 45) - #wrap (1_u64 << 52))
        let shrink     = toFloat(ExpTable[mirror + 1] + #wrap (opposite << 45) - #wrap (1_u64 << 52))
        let growRest   = fma(square, even + odd, toFloat(ExpTable[entry]) + r)
        let shrinkRest = fma(square, even - odd, toFloat(ExpTable[mirror]) - r)
        return Exponentials{grow, grow * growRest, shrink, shrink * shrinkRest}
    }

    // exp(x) / 2 for x above 40, up to infinity: both hyperbolic functions there.
    func expHalf(x: f64)->f64
    {
        if x > 711
        {
            return toFloat(Infinity)
        }

        let shifted   = fma(x, ExpInvStep, Rounder)
        let count     = shifted - Rounder
        let r         = fma(count, -ExpStepLow, fma(count, -ExpStep, x))
        let index     = toBits(shifted)
        let entry     = 2 * (index & 127)
        let square    = r * r
        let quadratic = fma(fma(Exp3, r, Exp2), square, fma(Exp1, r, Exp0))
        let rest      = fma(square, quadratic, toFloat(ExpTable[entry]) + r)
        let scale     = toFloat(ExpTable[entry + 1] + #wrap (index << 45) - #wrap (2_u64 << 52))
        return 2 * fma(scale, rest, scale)
    }

    // The quotient of two pairs, rounded once.
    #[Swag.Inline]
    func dividePairs(numerator, denominator: Pair)->f64
    {
        let inverse   = 1 / denominator.high
        let quotient  = numerator.high * inverse
        let remainder = fma(-quotient, denominator.high, numerator.high) + fma(-quotient, denominator.low, numerator.low)
        return fma(remainder, inverse, quotient)
    }

    #[Swag.Inline]
    func sinhPair(both: Exponentials)->Pair
    {
        let main = both.grow - both.shrink
        return Pair{main, ((both.grow - main) - both.shrink) + (both.growRest - both.shrinkRest)}
    }

    #[Swag.Inline]
    func coshPair(both: Exponentials)->Pair
    {
        let main = both.grow + both.shrink
        return Pair{main, ((both.grow - main) + both.shrink) + (both.growRest + both.shrinkRest)}
    }
}

// TRIGONOMETRY

#[Swag.ConstExpr, Swag.NoInline]
func sin(x: f64)->f64
{
    using __Math

    // Below 2^-27 the cube is lost, and the result keeps the sign of zero.
    let size = toBits(x) & ~SignBit
    if size - #wrap 0x3E40_0000_0000_0000 >= LargeAngle - 0x3E40_0000_0000_0000
    {
        return size < LargeAngle ? x : size < Infinity ? sinLarge(x, 0) : size == Infinity ? invalid() : x + x
    }

    return sinTurned(reduceSmall(x), 0)
}

#[Swag.ConstExpr, Swag.NoInline]
func cos(x: f64)->f64
{
    using __Math

    let size = toBits(x) & ~SignBit
    if size >= LargeAngle
    {
        return size < Infinity ? sinLarge(x, 64) : size == Infinity ? invalid() : x + x
    }

    return sinTurned(reduceSmall(x), 64)
}

#[Swag.ConstExpr, Swag.NoInline]
func tan(x: f64)->f64
{
    using __Math

    let size = toBits(x) & ~SignBit
    if size - #wrap 0x3E40_0000_0000_0000 >= LargeAngle - 0x3E40_0000_0000_0000
    {
        return size < LargeAngle ? x : size < Infinity ? tanLarge(x) : size == Infinity ? invalid() : x + x
    }

    return tanTurned(reduceSmall(x))
}

// INVERSE TRIGONOMETRY

#[Swag.ConstExpr, Swag.NoInline]
func asin(x: f64)->f64
{
    using __Math

    let bits = toBits(x)
    let size = bits & ~SignBit
    if size < 0x3FE0_0000_0000_0000
    {
        let square = x * x
        let angle  = asinPair(x, 0, square, fma(x, x, -square))
        return size < 0x3E40_0000_0000_0000 ? x : angle.high + angle.low
    }

    if size >= One
    {
        if size == One
        {
            return x * HalfPi1
        }

        return size > Infinity ? x + x : invalid()
    }

    let result = subtractTwice(HalfPi1, HalfPi2, asinOfRoot((1 - toFloat(size)) * 0.5))
    return withSign(result, bits & SignBit)
}

#[Swag.ConstExpr, Swag.NoInline]
func acos(x: f64)->f64
{
    using __Math

    let bits = toBits(x)
    let size = bits & ~SignBit
    if size < 0x3FE0_0000_0000_0000
    {
        let square = x * x
        let angle  = asinPair(x, 0, square, fma(x, x, -square))
        let main   = HalfPi1 - angle.high
        return main + (((HalfPi1 - main) - angle.high) + (HalfPi2 - angle.low))
    }

    if size >= One
    {
        if size == One
        {
            return bits == One ? 0 : 2 * HalfPi1
        }

        return size > Infinity ? x + x : invalid()
    }

    let angle = asinOfRoot((1 - toFloat(size)) * 0.5)
    return bits < SignBit ? 2 * angle.high + 2 * angle.low : subtractTwice(2 * HalfPi1, 2 * HalfPi2, angle)
}

#[Swag.ConstExpr, Swag.NoInline]
func atan(x: f64)->f64
{
    using __Math

    let bits = toBits(x)
    let size = bits & ~SignBit
    if size < 0x3FB0_0000_0000_0000
    {
        return size < 0x3E40_0000_0000_0000 ? x : x + atanRest(x)
    }

    if size >= Infinity
    {
        return size > Infinity ? x + x : toFloat(toBits(HalfPi1) | (bits & SignBit))
    }

    let value       = toFloat(size)
    var base        = HalfPi1
    var baseLow     = HalfPi2
    var numerator   = Pair{-1, 0}
    var denominator = Pair{value, 0}
    if size < 0x4030_0000_0000_0000
    {
        let interval = atanInterval(size)
        let center   = AtanTable[interval]
        base    = AtanTable[interval + 1]
        baseLow = AtanTable[interval + 2]
        let divisor = fma(value, center, 1)
        numerator   = Pair{value - center, 0}
        denominator = Pair{divisor, fma(value, center, 1 - divisor)}
    }

    let angle = addAtan(base, baseLow, numerator, denominator)
    return withSign(angle.high + angle.low, bits & SignBit)
}

#[Swag.ConstExpr, Swag.NoInline]
func atan2(y, x: f64)->f64
{
    using __Math

    let yBits = toBits(y)
    let xBits = toBits(x)
    let ySign = yBits & SignBit
    let ySize = yBits & ~SignBit
    let xSize = xBits & ~SignBit
    let left  = xBits >= SignBit
    if ySize > Infinity or xSize > Infinity
    {
        return x + y
    }

    if xSize == Infinity and ySize == Infinity
    {
        let eighth = left ? 3 * 0.5 * HalfPi1 : 0.5 * HalfPi1
        return toFloat(toBits(eighth) | ySign)
    }

    // Quotients so far from one that the angle is a multiple of pi / 2 or the quotient itself, with zeros
    // and infinities among them.
    let distance = cast(s64, ySize >> 52) - cast(s64, xSize >> 52)
    if ySize == 0 or xSize == Infinity or distance < -60
    {
        if left
        {
            return toFloat(toBits(2 * HalfPi1) | ySign)
        }

        return ySize == 0 ? y : y / toFloat(xSize)
    }

    if xSize == 0 or ySize == Infinity or distance > 60
    {
        return toFloat(toBits(HalfPi1) | ySign)
    }

    var height = toFloat(ySize)
    var width  = toFloat(xSize)
    if (xSize >> 52) - #wrap 200_u64 > 1600
    {
        // Keep the products below in range. Both numbers have close exponents here.
        let scale = toFloat(((xSize >> 52) > 1000 ? 1023_u64 - 220 : 1023_u64 + 220) << 52)
        height *= scale
        width  *= scale
    }

    let quotient = height / width
    let size     = toBits(quotient)
    var angle: Pair
    if size < 0x3FB0_0000_0000_0000
    {
        angle = Pair{quotient, fma(-quotient, width, height) / width + atanRest(quotient)}
    }
    else if size < 0x4030_0000_0000_0000
    {
        // The numerator is exact, and the denominator keeps the error of its product and of its sum.
        let interval = atanInterval(size)
        let center   = AtanTable[interval]
        let near     = center * width
        let far      = center * height
        let divisor  = far + width
        let back     = divisor - far
        let error    = (far - (divisor - back)) + (width - back) + fma(center, height, -far)
        angle = addAtan(AtanTable[interval + 1], AtanTable[interval + 2], Pair{height - near, -fma(center, width, -near)}, Pair{divisor, error})
    }
    else
    {
        angle = addAtan(HalfPi1, HalfPi2, Pair{-width, 0}, Pair{height, 0})
    }

    var result = angle.high + angle.low
    if left
    {
        const Pi = 2 * HalfPi1
        let main = Pi - angle.high
        result = main + (((Pi - main) - angle.high) + (2 * HalfPi2 - angle.low))
    }

    return withSign(result, ySign)
}

// LOGARITHMS

#[Swag.ConstExpr, Swag.NoInline]
func log(x: f64)->f64
{
    using __Math

    var bits = toBits(x)
    if not isNormal(bits)
    {
        if not isPositiveFinite(bits)
        {
            return logSpecial(x)
        }

        bits = normalizeBits(bits)
    }

    let value = logPair(bits)
    return value.high + value.low
}

#[Swag.ConstExpr, Swag.NoInline]
func log2(x: f64)->f64
{
    using __Math

    var bits = toBits(x)
    if not isNormal(bits)
    {
        if not isPositiveFinite(bits)
        {
            return logSpecial(x)
        }

        bits = normalizeBits(bits)
    }

    return scalePair(logPair(bits), InvLn2, InvLn2Low)
}

#[Swag.ConstExpr, Swag.NoInline]
func log10(x: f64)->f64
{
    using __Math

    var bits = toBits(x)
    if not isNormal(bits)
    {
        if not isPositiveFinite(bits)
        {
            return logSpecial(x)
        }

        bits = normalizeBits(bits)
    }

    return scalePair(logPair(bits), InvLn10, InvLn10Low)
}

// EXPONENTIALS

#[Swag.ConstExpr, Swag.NoInline]
func exp(x: f64)->f64
{
    using __Math

    let bits = toBits(x)
    let size = bits & ~SignBit
    if size - #wrap 0x3C90_0000_0000_0000 >= 0x4086_1800_0000_0000 - 0x3C90_0000_0000_0000
    {
        if size < 0x3C90_0000_0000_0000
        {
            return 1 + x
        }

        if size > Infinity
        {
            return x + x
        }

        if x > 709.782712893384_f64
        {
            return toFloat(Infinity)
        }

        if x < -745.1332191019412_f64
        {
            return 0
        }
    }

    let shifted = fma(x, ExpInvStep, Rounder)
    return expReduced(x, reduceExp(x, shifted - Rounder), shifted)
}

#[Swag.ConstExpr, Swag.NoInline]
func exp2(x: f64)->f64
{
    using __Math

    let size    = toBits(x) & ~SignBit
    let extreme = size - #wrap 0x3C90_0000_0000_0000 >= 0x408F_F000_0000_0000 - 0x3C90_0000_0000_0000
    if extreme
    {
        if size < 0x3C90_0000_0000_0000
        {
            return 1 + x
        }

        if size > Infinity
        {
            return x + x
        }

        if x >= 1024
        {
            return toFloat(Infinity)
        }

        if x <= -1075
        {
            return 0
        }
    }

    // The number is count / 128 + r exactly.
    const Shift = Rounder / 128
    let shifted   = x + Shift
    let count     = shifted - Shift
    let r         = x - count
    let index     = toBits(shifted)
    let entry     = 2 * (index & 127)
    let square    = r * r
    let tail      = fma(fma(Exp24, r, Exp23), square, fma(Exp22, r, Exp21))
    let rest      = fma(square, tail, fma(r, Exp20, toFloat(ExpTable[entry])))
    let scaleBits = ExpTable[entry + 1] + #wrap (index << 45)
    if extreme
    {
        return scaleSpecial(scaleBits, rest, cast #bit (u64, count))
    }

    let scale = toFloat(scaleBits)
    return fma(scale, rest, scale)
}

#[Swag.ConstExpr, Swag.NoInline]
func pow(x, y: f64)->f64
{
    using __Math

    // Exponents below the first bound send every number to one, and those from the second one send all but one to
    // infinity or to zero.
    const TinyPower = 0x3BE0_0000_0000_0000_u64
    const HugePower = 0x43F0_0000_0000_0000_u64

    var base  = toBits(x)
    let yBits = toBits(y)
    let ySize = yBits & ~SignBit
    var sign  = 0_u64
    if not isNormal(base) or ySize - #wrap TinyPower >= HugePower - TinyPower
    {
        let size = base & ~SignBit
        if size == 0 or size >= Infinity or ySize == 0 or ySize >= Infinity
        {
            return powSpecial(x, y)
        }

        if base >= SignBit
        {
            // A negative number has a real power only for an integer.
            let kind = parity(yBits)
            if kind == 0
            {
                return invalid()
            }

            sign = kind == 1 ? SignBit : 0
        }

        if size == One or ySize < TinyPower
        {
            return toFloat(One | sign)
        }

        if ySize >= HugePower
        {
            return toFloat(((size > One) == (yBits < SignBit) ? Infinity : 0_u64) | sign)
        }

        base = size < Normal ? normalizeBits(size) : size
    }

    let logarithm   = logPrecise(base)
    let precise     = normalize(logarithm.high, logarithm.low)
    let product     = y * precise.high
    let productLow  = fma(y, precise.high, -product) + y * precise.low
    let productSize = toBits(product) & ~SignBit
    if productSize >= 0x4087_5000_0000_0000
    {
        return toFloat((product > 0 ? Infinity : 0_u64) | sign)
    }

    let shifted = fma(product, ExpInvStep, Rounder)
    let result  = expReduced(product, reduceExp(product, shifted - Rounder) + productLow, shifted)
    return sign ? -result : result
}

// HYPERBOLIC FUNCTIONS

#[Swag.ConstExpr, Swag.NoInline]
func sinh(x: f64)->f64
{
    using __Math

    let bits = toBits(x)
    let size = bits & ~SignBit
    if size < One
    {
        if size < 0x3E40_0000_0000_0000
        {
            return x
        }

        let square = x * x
        let fourth = square * square
        let tail   = fma(fma(Sinh6, square, Sinh5), fourth, fma(Sinh4, square, Sinh3))
        return addExactCube(x, square, Sinh0, fma(tail, fourth, fma(Sinh2, square, Sinh1)) * square)
    }

    let value = toFloat(size)
    if size > Infinity
    {
        return x + x
    }

    if value >= 40
    {
        return withSign(expHalf(value), bits & SignBit)
    }

    let pair = sinhPair(expBoth(value))
    return withSign(pair.high + pair.low, bits & SignBit)
}

#[Swag.ConstExpr, Swag.NoInline]
func cosh(x: f64)->f64
{
    using __Math

    let size  = toBits(x) & ~SignBit
    let value = toFloat(size)
    if size > Infinity
    {
        return x + x
    }

    if value >= 40
    {
        return expHalf(value)
    }

    let pair = coshPair(expBoth(value))
    return pair.high + pair.low
}

#[Swag.ConstExpr, Swag.NoInline]
func tanh(x: f64)->f64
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
        let first  = fma(fma(Tanh4, square, Tanh3), fourth, fma(Tanh2, square, Tanh1))
        let second = fma(fma(Tanh8, square, Tanh7), fourth, fma(Tanh6, square, Tanh5))
        return addExactCube(x, square, Tanh0, fma(second, fourth * fourth, first) * square)
    }

    let value = toFloat(size)
    if value >= 20 or size > Infinity
    {
        return size > Infinity ? x + x : toFloat(One | (bits & SignBit))
    }

    let both        = expBoth(value)
    let numerator   = sinhPair(both)
    let denominator = coshPair(both)
    let result      = dividePairs(normalize(numerator.high, numerator.low), normalize(denominator.high, denominator.low))
    return withSign(result, bits & SignBit)
}
