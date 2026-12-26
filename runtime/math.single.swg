#global #[Swag.StrictSafety, Swag.NeverLocks]

// The 'f32' functions of 'math.swg'. They compute with 'f64' operations, whose spare digits replace the pairs
// and the rounding errors that the 'f64' functions carry, and round once at the end.

#global #[Swag.StrictFloat, Swag.Safety(.Overflow | .Math | .NaN, false)]

namespace __Math
{
    const Infinity32 = 0x7F80_0000_u32

    // Numbers below 2^28, for 'reduceSmall32'.
    const LargeAngle32 = 0x4D80_0000_u32

    #[Swag.Inline]
    func single(value: f64)->f32 => cast(f32, value)

    #[Swag.Inline]
    func withSign32(value: f32, sign: u32)->f32 => value * toFloat32(0x3F80_0000 | sign)

    #[Swag.Inline]
    func invalid32()->f32 => toFloat32(0x7FC0_0000)

    // Removes the closest multiple of pi / 128 from a number below 2^28.
    #[Swag.Inline]
    func reduceSmall32(x: f64)->Angle
    {
        let shifted = fma(x, AngleInvStep, Rounder)
        let count   = shifted - Rounder
        return Angle{fma(-count, AngleStep2, fma(-count, AngleStep1, x)), 0, toBits(shifted)}
    }

    // The same for any finite 'f32' of at least 2^28, whose 24 bits need one word of the product where 'reduceLarge'
    // needs two.
    #[Swag.Inline]
    func reduceLarge32(x: f32)->Angle
    {
        let bits     = toBits32(x)
        let exponent = ((bits >> 23) & 0xFF) - 150
        let mantissa = cast(u64, (bits & 0x007F_FFFF) | 0x0080_0000) << (exponent & 7)
        let word     = exponent >> 3
        let product  = (mantissa * #wrap TwoOverPiSteps[word]) + #wrap ((mantissa * (TwoOverPiSteps[word + 8] >> 32)) >> 32)

        // The 64 bits are a fraction of the circle: the eight first ones count the steps. The angle of the
        // opposite number is the opposite fraction.
        let sign  = 0_u64 - #wrap cast(u64, bits >> 31)
        let turn  = (product ^ sign) - #wrap sign
        let step  = (turn + #wrap (1_u64 << 55)) >> 56
        let angle = cast(f64, cast #bit (s64, turn - #wrap (step << 56))) * (HalfPi1 * toFloat((1023_u64 - 62) << 52))
        return Angle{angle, 0, step}
    }

    // sin(angle + turn * pi / 128), from the addition formula.
    #[Swag.Inline]
    func sinTurned32(angle: Angle, turn: u64)->f64
    {
        let x      = angle.high
        let index  = angle.step + #wrap turn
        let square = x * x
        let sine   = fma(x * square, fma(SinF1, square, SinF0), x)
        let table  = SinTable[2 * (index & 255)]
        return fma(SinTable[2 * ((index + #wrap 64) & 255)], sine, fma(table * square, fma(CosF1, square, CosF0), table))
    }

    // (asin(x) - x) / x^3 for x^2.
    #[Swag.Inline]
    func asinCubic32(square: f64)->f64
    {
        let fourth = square * square
        let first  = fma(fma(AsinF3, square, AsinF2), fourth, fma(AsinF1, square, AsinF0))
        let second = fma(fma(AsinF7, square, AsinF6), fourth, fma(AsinF5, square, AsinF4))
        return fma(second, fourth * fourth, first)
    }

    #[Swag.Inline]
    func atanSmall32(x: f64)->f64
    {
        let square = x * x
        return fma(x * square, fma(fma(AtanF2, square, AtanF1), square, AtanF0), x)
    }

    // The bits of the smallest normal number. The next functions have the uses of their 'f64' versions.
    const Normal32 = 0x0080_0000_u32

    #[Swag.Inline]
    func isNormal32(bits: u32)->bool => bits - #wrap Normal32 < Infinity32 - Normal32

    #[Swag.Inline]
    func normalizeBits32(bits: u32)->u32 => toBits32(toFloat32(bits) * 8388608) - #wrap (23_u32 << 23)

    // ln(x) for a positive finite number given by its bits, normalized. The steps are those of 'reduceLog'.
    #[Swag.Inline]
    func logSingle(bits: u32)->f64
    {
        let offset   = bits - #wrap 0x3F34_AAA8
        let interval = cast(u64, (offset >> 16) & 127) * 3
        let reduced  = cast(f64, toFloat32(bits - #wrap (offset & 0xFF80_0000)))
        let r        = fma(reduced, LogTable[interval], -1)

        // A large exponent of 'pow' multiplies the error: both parts of the table count.
        let base   = fma(cast(f64, cast #bit (s32, offset) >> 23), Ln2, LogTable[interval + 1] + LogTable[interval + 2])
        let square = r * r
        return fma(square, fma(square, fma(LogF2, r, LogF1), fma(LogF0, r, -0.5)), base + r)
    }

    // log2(x) with the same steps. The factor is in the coefficients: a last product would delay the result.
    #[Swag.Inline]
    func log2Single(bits: u32)->f64
    {
        let offset   = bits - #wrap 0x3F34_AAA8
        let interval = cast(u64, (offset >> 16) & 127) * 2
        let reduced  = cast(f64, toFloat32(bits - #wrap (offset & 0xFF80_0000)))
        let r        = fma(reduced, Log2Table[interval], -1)
        let base     = cast(f64, cast #bit (s32, offset) >> 23) + Log2Table[interval + 1]
        let tail     = fma(LogF2 * InvLn2, r, LogF1 * InvLn2)
        let square   = r * r
        return fma(square, fma(square, tail, fma(LogF0 * InvLn2, r, -0.5 * InvLn2)), fma(r, InvLn2, base))
    }

    // ln(x) with the same steps, for a positive normal 'f64'.
    #[Swag.Inline]
    func logDouble(x: f64)->f64
    {
        let part   = reduceLog(toBits(x))
        let square = part.r * part.r
        return fma(square, fma(square, fma(LogF2, part.r, LogF1), fma(LogF0, part.r, -0.5)), part.high + part.low + part.r)
    }

    // What a logarithm returns for a number that is not positive and finite.
    func logSpecial32(x: f32)->f32
    {
        let size = toBits32(x) & ~SignBit32
        if size == 0
        {
            return toFloat32(Infinity32 | SignBit32)
        }

        return toBits32(x) == Infinity32 or size > Infinity32 ? x + x : invalid32()
    }

    #[Swag.Inline]
    func isPositiveFinite32(bits: u32)->bool => bits - #wrap 1 < Infinity32 - 1

    // exp(x), for a result in the range of an 'f64'.
    #[Swag.Inline]
    func expSingle(x: f64)->f64
    {
        let shifted = fma(x, ExpInvStep, Rounder)
        let r       = fma(x, ExpInvStep, Rounder - shifted)
        let index   = toBits(shifted)
        let scale   = toFloat(ExpTable[2 * (index & 127) + 1] + #wrap (index << 45))
        return scale * fma(fma(ExpF2, r, ExpF1), r * r, fma(ExpF0, r, 1))
    }

    // 2^x, for a result in the range of an 'f64'. The steps of 'expSingle' have an exact first product here: the
    // polynomial takes the factor 128 instead.
    #[Swag.Inline]
    func exp2Single(x: f64)->f64
    {
        let shifted = x + Rounder / 128
        let r       = x - (shifted - Rounder / 128)
        let index   = toBits(shifted)
        let scale   = toFloat(ExpTable[2 * (index & 127) + 1] + #wrap (index << 45))
        return scale * fma(fma(ExpF2 * 128 * 128 * 128, r, ExpF1 * 128 * 128), r * r, fma(ExpF0 * 128, r, 1))
    }

    // exp(x) and exp(-x), for a positive number: a larger one than 200 counts as 200.
    #[Swag.Inline]
    func expBoth32(size: u32)->Pair
    {
        let x        = Swag.min(cast(f64, toFloat32(size)), 200)
        let shifted  = fma(x, ExpInvStep, Rounder)
        let r        = fma(x, ExpInvStep, Rounder - shifted)
        let index    = toBits(shifted)
        let opposite = 0_u64 - #wrap index
        let square   = r * r
        let even     = fma(ExpF1, square, 1)
        let odd      = r * fma(ExpF2, square, ExpF0)
        let grow     = toFloat(ExpTable[2 * (index & 127) + 1] + #wrap (index << 45))
        let shrink   = toFloat(ExpTable[2 * (opposite & 127) + 1] + #wrap (opposite << 45))
        return Pair{grow * (even + odd), shrink * (even - odd)}
    }

    #[Swag.Inline]
    func tanTurned32(angle: Angle)->f32 => single(sinTurned32(angle, 0) / sinTurned32(angle, 64))

    // The uncommon arguments of the trigonometric functions: the common ones then need no memory for the angle.
    #[Swag.NoInline]
    func sinLarge32(x: f32, turn: u64)->f32 => single(sinTurned32(reduceLarge32(x), turn))

    #[Swag.NoInline]
    func tanLarge32(x: f32)->f32 => tanTurned32(reduceLarge32(x))

    // Below this number, the cube of an angle is lost.
    const SmallAngle32 = 0x3980_0000_u32
}

// TRIGONOMETRY

#[Swag.ConstExpr, Swag.NoInline]
func sin(x: f32)->f32
{
    using __Math

    let size = toBits32(x) & ~SignBit32
    if size - #wrap SmallAngle32 >= LargeAngle32 - SmallAngle32
    {
        return size < LargeAngle32 ? x : size < Infinity32 ? sinLarge32(x, 0) : size == Infinity32 ? invalid32() : x + x
    }

    return single(sinTurned32(reduceSmall32(cast(f64, x)), 0))
}

#[Swag.ConstExpr, Swag.NoInline]
func cos(x: f32)->f32
{
    using __Math

    let size = toBits32(x) & ~SignBit32
    if size >= LargeAngle32
    {
        return size < Infinity32 ? sinLarge32(x, 64) : size == Infinity32 ? invalid32() : x + x
    }

    return single(sinTurned32(reduceSmall32(cast(f64, x)), 64))
}

#[Swag.ConstExpr, Swag.NoInline]
func tan(x: f32)->f32
{
    using __Math

    let size = toBits32(x) & ~SignBit32
    if size - #wrap SmallAngle32 >= LargeAngle32 - SmallAngle32
    {
        return size < LargeAngle32 ? x : size < Infinity32 ? tanLarge32(x) : size == Infinity32 ? invalid32() : x + x
    }

    return tanTurned32(reduceSmall32(cast(f64, x)))
}

// INVERSE TRIGONOMETRY

#[Swag.ConstExpr, Swag.NoInline]
func asin(x: f32)->f32
{
    using __Math

    let bits  = toBits32(x)
    let size  = bits & ~SignBit32
    let value = cast(f64, x)
    if size < 0x3F00_0000
    {
        let square = value * value
        return size < 0x3980_0000 ? x : single(fma(value * square, asinCubic32(square), value))
    }

    if size > 0x3F80_0000
    {
        return size > Infinity32 ? x + x : invalid32()
    }

    let square = (1 - cast(f64, toFloat32(size))) * 0.5
    let root   = Swag.sqrt(square)
    let result = single(HalfPi1 - 2 * fma(root * square, asinCubic32(square), root))
    return withSign32(result, bits & SignBit32)
}

#[Swag.ConstExpr, Swag.NoInline]
func acos(x: f32)->f32
{
    using __Math

    let bits  = toBits32(x)
    let size  = bits & ~SignBit32
    let value = cast(f64, x)
    if size < 0x3F00_0000
    {
        let square = value * value
        return single(HalfPi1 - fma(value * square, asinCubic32(square), value))
    }

    if size > 0x3F80_0000
    {
        return size > Infinity32 ? x + x : invalid32()
    }

    let square = (1 - cast(f64, toFloat32(size))) * 0.5
    let root   = Swag.sqrt(square)
    let result = 2 * fma(root * square, asinCubic32(square), root)
    return single(bits < SignBit32 ? result : 2 * HalfPi1 - result)
}

#[Swag.ConstExpr, Swag.NoInline]
func atan(x: f32)->f32
{
    using __Math

    let bits = toBits32(x)
    let size = bits & ~SignBit32
    if size < 0x3D80_0000
    {
        return size < 0x3980_0000 ? x : single(atanSmall32(cast(f64, x)))
    }

    if size > Infinity32
    {
        return x + x
    }

    let value = cast(f64, toFloat32(size))
    var result: f64
    if size < 0x4180_0000
    {
        let interval = atanInterval(toBits(value))
        let center   = AtanTable[interval]
        result = AtanTable[interval + 1] + atanSmall32((value - center) / fma(value, center, 1))
    }
    else
    {
        result = HalfPi1 + atanSmall32(-1 / value)
    }

    return withSign32(single(result), bits & SignBit32)
}

#[Swag.ConstExpr, Swag.NoInline]
func atan2(y, x: f32)->f32
{
    using __Math

    let sign  = toBits32(y) & SignBit32
    let ySize = toBits32(y) & ~SignBit32
    let xSize = toBits32(x) & ~SignBit32
    let left  = toBits32(x) >= SignBit32
    if ySize > Infinity32 or xSize > Infinity32
    {
        return x + y
    }

    var angle: f64
    if ySize == 0 or (xSize == Infinity32 and ySize != Infinity32)
    {
        angle = 0
    }
    else if ySize == Infinity32 and xSize == Infinity32
    {
        angle = 0.5 * HalfPi1
    }
    else
    {
        let height = cast(f64, toFloat32(ySize))
        let width  = cast(f64, toFloat32(xSize))
        if height < width * 0.0625
        {
            angle = atanSmall32(height / width)
        }
        else if height < width * 16
        {
            let interval = atanInterval(toBits(height / width))
            let center   = AtanTable[interval]
            angle = AtanTable[interval + 1] + atanSmall32(fma(-center, width, height) / fma(center, height, width))
        }
        else
        {
            angle = HalfPi1 + atanSmall32(-width / height)
        }
    }

    let result = single(left ? 2 * HalfPi1 - angle : angle)
    return withSign32(result, sign)
}

// LOGARITHMS

#[Swag.ConstExpr, Swag.NoInline]
func log(x: f32)->f32
{
    using __Math

    var bits = toBits32(x)
    if not isNormal32(bits)
    {
        if not isPositiveFinite32(bits)
        {
            return logSpecial32(x)
        }

        bits = normalizeBits32(bits)
    }

    return single(logSingle(bits))
}

#[Swag.ConstExpr, Swag.NoInline]
func log2(x: f32)->f32
{
    using __Math

    var bits = toBits32(x)
    if not isNormal32(bits)
    {
        if not isPositiveFinite32(bits)
        {
            return logSpecial32(x)
        }

        bits = normalizeBits32(bits)
    }

    return single(log2Single(bits))
}

#[Swag.ConstExpr, Swag.NoInline]
func log10(x: f32)->f32
{
    using __Math

    var bits = toBits32(x)
    if not isNormal32(bits)
    {
        if not isPositiveFinite32(bits)
        {
            return logSpecial32(x)
        }

        bits = normalizeBits32(bits)
    }

    return single(logSingle(bits) * InvLn10)
}

// EXPONENTIALS

#[Swag.ConstExpr, Swag.NoInline]
func exp(x: f32)->f32
{
    using __Math

    // Beyond 200 the result has long been infinite or zero. The comparison sends NaN there too.
    if not (Swag.abs(x) < 200)
    {
        return x != x ? x + x : x > 0 ? toFloat32(Infinity32) : 0
    }

    return single(expSingle(cast(f64, x)))
}

#[Swag.ConstExpr, Swag.NoInline]
func exp2(x: f32)->f32
{
    using __Math

    if not (Swag.abs(x) < 200)
    {
        return x != x ? x + x : x > 0 ? toFloat32(Infinity32) : 0
    }

    return single(exp2Single(cast(f64, x)))
}

#[Swag.ConstExpr, Swag.NoInline]
func pow(x, y: f32)->f32
{
    using __Math

    var base  = toBits32(x)
    let ySize = toBits32(y) & ~SignBit32
    var sign  = 0_u32
    if not isNormal32(base) or ySize - #wrap 1 >= Infinity32 - 1
    {
        let size = base & ~SignBit32
        if size == 0 or size >= Infinity32 or ySize == 0 or ySize >= Infinity32
        {
            return single(powSpecial(cast(f64, x), cast(f64, y)))
        }

        // A negative number has a real power only for an integer.
        if base >= SignBit32
        {
            let kind = parity(toBits(cast(f64, y)))
            if kind == 0
            {
                return invalid32()
            }

            sign = kind == 1 ? SignBit32 : 0
        }

        base = size < Normal32 ? normalizeBits32(size) : size
    }

    let exponent = cast(f64, y) * log2Single(base)
    if Swag.abs(exponent) >= 200
    {
        return toFloat32((exponent > 0 ? Infinity32 : 0_u32) | sign)
    }

    let result = single(exp2Single(exponent))
    return sign ? -result : result
}

// HYPERBOLIC FUNCTIONS

#[Swag.ConstExpr, Swag.NoInline]
func sinh(x: f32)->f32
{
    using __Math

    let bits = toBits32(x)
    let size = bits & ~SignBit32
    if size < 0x3F80_0000
    {
        let value  = cast(f64, x)
        let square = value * value
        let fourth = square * square
        let cubic  = fma(fma(SinhF4, fourth, fma(SinhF3, square, SinhF2)), fourth, fma(SinhF1, square, SinhF0))
        return size < 0x3980_0000 ? x : single(fma(value * square, cubic, value))
    }

    if size > Infinity32
    {
        return x + x
    }

    let both = expBoth32(size)
    return withSign32(single(0.5 * (both.high - both.low)), bits & SignBit32)
}

#[Swag.ConstExpr, Swag.NoInline]
func cosh(x: f32)->f32
{
    using __Math

    let size = toBits32(x) & ~SignBit32
    if size > Infinity32
    {
        return x + x
    }

    let both = expBoth32(size)
    return single(0.5 * (both.high + both.low))
}

#[Swag.ConstExpr, Swag.NoInline]
func tanh(x: f32)->f32
{
    using __Math

    let bits = toBits32(x)
    let size = bits & ~SignBit32
    if size < 0x3E80_0000
    {
        let value  = cast(f64, x)
        let square = value * value
        let fourth = square * square
        let cubic  = fma(fma(TanhF4, fourth, fma(TanhF3, square, TanhF2)), fourth, fma(TanhF1, square, TanhF0))
        return size < 0x3980_0000 ? x : single(fma(value * square, cubic, value))
    }

    if size > Infinity32
    {
        return x + x
    }

    let growth = expSingle(2 * Swag.min(cast(f64, toFloat32(size)), 20))
    return withSign32(single((growth - 1) / (growth + 1)), bits & SignBit32)
}
