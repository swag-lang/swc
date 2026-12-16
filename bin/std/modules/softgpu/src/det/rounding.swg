#global public
#global namespace Det
#global #[Swag.Safety(.All, false)]

// Holds the two results of [[SoftGpu.Det.modf]].
struct Modf
{
    public
    {
        fraction: f32     // Fractional part, with the sign of the argument.
        whole:    f32     // Integral part, rounded toward zero, with the sign of the argument.
    }
}

// Holds the two results of [[SoftGpu.Det.frexp]].
struct Frexp
{
    public
    {
        significand: f32     // Magnitude in `[0.5, 1)`, with the sign of the argument; the argument itself for 0, infinity and NaN.
        exponent:    s32     // Power of two such that `significand * 2^exponent` equals the argument; 0 for 0, infinity and NaN.
    }
}

// Rounds `x` toward minus infinity.
//
// The operation is exact for every input. Zeros, infinities and NaN are returned unchanged.
func floor(x: f32)->f32
{
    let b = bitsOf(x)
    let e = cast(s32, (b >> 23) & 0xFF) - 127
    if e >= 23
    {
        return x
    }

    let negative = (b & SignBit) != 0
    if e < 0
    {
        if (b & AbsMask) == 0
        {
            return x
        }

        return negative ? -1.0 : 0.0
    }

    let mask = 0x007FFFFF_u32 >> cast(u32, e)
    if (b & mask) == 0
    {
        return x
    }

    var r = b & ~mask
    if negative
    {
        r += 0x00800000_u32 >> cast(u32, e)
    }

    return f32FromBits(r)
}

// Rounds `x` toward plus infinity.
//
// The operation is exact for every input. Zeros, infinities and NaN are returned unchanged; a
// negative value above `-1` gives `-0`.
func ceil(x: f32)->f32
{
    let b = bitsOf(x)
    let e = cast(s32, (b >> 23) & 0xFF) - 127
    if e >= 23
    {
        return x
    }

    let negative = (b & SignBit) != 0
    if e < 0
    {
        if (b & AbsMask) == 0
        {
            return x
        }

        return negative ? f32FromBits(SignBit) : 1.0
    }

    let mask = 0x007FFFFF_u32 >> cast(u32, e)
    if (b & mask) == 0
    {
        return x
    }

    var r = b & ~mask
    if not negative
    {
        r += 0x00800000_u32 >> cast(u32, e)
    }

    return f32FromBits(r)
}

// Rounds `x` toward zero.
//
// The operation is exact for every input. Zeros, infinities and NaN are returned unchanged.
func trunc(x: f32)->f32
{
    let b = bitsOf(x)
    let e = cast(s32, (b >> 23) & 0xFF) - 127
    if e >= 23
    {
        return x
    }

    if e < 0
    {
        return f32FromBits(b & SignBit)
    }

    return f32FromBits(b & ~(0x007FFFFF_u32 >> cast(u32, e)))
}

// Rounds `x` to the nearest integer, halfway cases away from zero.
//
// This is the GLSL `Round` operation as the repository defines it; see [[SoftGpu.Det.roundEven]]
// for the halfway-to-even form. The operation is exact for every input. Zeros, infinities and
// NaN are returned unchanged.
func round(x: f32)->f32
{
    let b = bitsOf(x)
    let e = cast(s32, (b >> 23) & 0xFF) - 127
    if e >= 23
    {
        return x
    }

    let sign = b & SignBit
    if e < -1
    {
        return f32FromBits(sign)
    }

    if e == -1
    {
        return f32FromBits(sign | 0x3F800000)
    }

    let shift = cast(u32, e)
    var r     = (b & AbsMask) + (0x00400000_u32 >> shift)
    r &= ~(0x007FFFFF_u32 >> shift)
    return f32FromBits(sign | r)
}

// Rounds `x` to the nearest integer, halfway cases to the even neighbour.
//
// The operation is exact for every input. Zeros, infinities and NaN are returned unchanged.
func roundEven(x: f32)->f32
{
    let b = bitsOf(x)
    let e = cast(s32, (b >> 23) & 0xFF) - 127
    if e >= 23
    {
        return x
    }

    let sign = b & SignBit
    let mag  = b & AbsMask
    if e < -1
    {
        return f32FromBits(sign)
    }

    if e == -1
    {
        // The interval [0.5, 1) rounds to 1, except 0.5 itself, which ties to 0.
        return f32FromBits(mag == 0x3F000000 ? sign : sign | 0x3F800000)
    }

    let fractionBits = cast(u32, 23 - e)
    let unit         = 1_u32 << fractionBits
    let half         = unit >> 1
    let frac         = mag & (unit - 1)
    var r            = mag & ~(unit - 1)
    if frac > half or (frac == half and (r & unit) != 0)
    {
        r += unit
    }

    return f32FromBits(sign | r)
}

// Returns `x - floor(x)`, computed as the GLSL specification defines it.
//
// A tiny negative argument therefore gives exactly `1`. NaN gives NaN, and so does an
// infinity, whose fractional part is undefined.
func fract(x: f32)->f32
{
    let b = bitsOf(x)
    if isNanBits(b)
    {
        return x
    }

    if isInfBits(b)
    {
        return nan()
    }

    return x - floor(x)
}

// Splits `x` into its integral and fractional parts, both with the sign of `x`.
//
// The split is exact. An infinity has the fractional part `0`; NaN gives NaN twice.
func modf(x: f32)->Modf
{
    let b = bitsOf(x)
    if isNanBits(b)
    {
        return {x, x}
    }

    if isInfBits(b)
    {
        return {f32FromBits(b & SignBit), x}
    }

    let whole = trunc(x)
    let frac  = x - whole
    return {f32FromBits((bitsOf(frac) & AbsMask) | (b & SignBit)), whole}
}

// Splits `x` into a significand in `[0.5, 1)` and a power of two.
//
// The split is exact, denormal arguments included. Zero, infinity and NaN return themselves
// with the exponent 0.
func frexp(x: f32)->Frexp
{
    let b        = bitsOf(x)
    let sign     = b & SignBit
    let expField = cast(s32, (b >> 23) & 0xFF)
    var mantissa = b & 0x007FFFFF
    if expField == 255 or (expField == 0 and mantissa == 0)
    {
        return {x, 0}
    }

    if expField != 0
    {
        return {f32FromBits(sign | (126_u32 << 23) | mantissa), expField - 126}
    }

    // Denormal: shift the leading one up to bit 23.
    let shift = cast(s32, Swag.leadingZeros(mantissa)) - 8
    mantissa = (mantissa << cast(u32, shift)) & 0x007FFFFF
    return {f32FromBits(sign | (126_u32 << 23) | mantissa), -125 - shift}
}

// Returns `x * 2^exponent`, rounded once.
//
// The result is correctly rounded even when it is denormal, and it overflows to infinity or
// underflows to zero as IEEE 754 requires. Zero, infinity and NaN are returned unchanged.
func ldexp(x: f32, exponent: s32)->f32
{
    let b = bitsOf(x)
    if (b & AbsMask) == 0 or (b & AbsMask) >= InfBits
    {
        return x
    }

    let k = exponent < -400 ? -400 : (exponent > 400 ? 400 : exponent)
    return cast(f32, cast(f64, x) * pow2(k))
}
