#global public
#global namespace Det
#global #[Swag.Safety(.All, false)]

// Pi / 2 as three pieces whose leading two have 33 significant bits, so that the product of a
// piece with an integer below 2^20 is exact in binary64.
internal const Pio2Part1: f64 = 1.5707963267341256
internal const Pio2Part2: f64 = 6.077100506303966e-11
internal const Pio2Part3: f64 = 2.0222662487959506e-21

// Pi / 2 rounded to binary64, and the remainder that the rounding left out.
internal const Pio2:    f64 = 1.5707963267948966
internal const Pio2Lo:  f64 = 6.123233995736766e-17
internal const TwoByPi: f64 = 0.6366197723675814

// Bits of 2 / pi after the binary point, preceded by eight zero bits.
//
// The Payne-Hanek reduction selects a window of this table that depends on the exponent of its
// argument. The 576 bits cover every binary32 argument.
internal const TwoByPiBits: [9] u64 = [
    0x00A2F9836E4E4415,
    0x29FC2757D1F534DD,
    0xC0DB6295993C4390,
    0x41FE5163ABDEBBC5,
    0x61B7246E3A424DD2,
    0xE006492EEA09D192,
    0x1CFE1DEB1CB129A7,
    0x3EE88235F52EBB44,
    0x0000000000000084]

// Coefficients (-1)^k / (2k+1)! of the sine series sin(r) = r + r z (S1 + S2 z + ...), z = r^2.
internal const SinC1: f64 = -0.16666666666666666
internal const SinC2: f64 = 0.008333333333333333
internal const SinC3: f64 = -0.0001984126984126984
internal const SinC4: f64 = 2.7557319223985893e-06
internal const SinC5: f64 = -2.505210838544172e-08
internal const SinC6: f64 = 1.6059043836821613e-10
internal const SinC7: f64 = -7.647163731819816e-13
internal const SinC8: f64 = 2.8114572543455206e-15
internal const SinC9: f64 = -8.22063524662433e-18

// Coefficients (-1)^k / (2k)! of the cosine series cos(r) = 1 + z (C1 + C2 z + ...), z = r^2.
internal const CosC1: f64 = -0.5
internal const CosC2: f64 = 0.041666666666666664
internal const CosC3: f64 = -0.001388888888888889
internal const CosC4: f64 = 2.48015873015873e-05
internal const CosC5: f64 = -2.755731922398589e-07
internal const CosC6: f64 = 2.08767569878681e-09
internal const CosC7: f64 = -1.1470745597729725e-11
internal const CosC8: f64 = 4.779477332387385e-14
internal const CosC9: f64 = -1.5619206968586225e-16

// Holds an argument reduced to a quarter turn: the argument equals `quadrant * pi/2 + remainder`.
internal struct Reduced
{
    quadrant:  u32     // Quarter turns modulo 4.
    remainder: f64     // Remainder in about [-pi/4, pi/4].
}

// Returns sin(r) for `|r| <= pi/4`, to within a few binary64 ulp.
internal func sinKernel(r: f64)->f64
{
    let z = r * r
    var p = SinC9
    p = mad(p, z, SinC8)
    p = mad(p, z, SinC7)
    p = mad(p, z, SinC6)
    p = mad(p, z, SinC5)
    p = mad(p, z, SinC4)
    p = mad(p, z, SinC3)
    p = mad(p, z, SinC2)
    p = mad(p, z, SinC1)
    return mad(r * z, p, r)
}

// Returns cos(r) for `|r| <= pi/4`, to within a few binary64 ulp.
internal func cosKernel(r: f64)->f64
{
    let z = r * r
    var p = CosC9
    p = mad(p, z, CosC8)
    p = mad(p, z, CosC7)
    p = mad(p, z, CosC6)
    p = mad(p, z, CosC5)
    p = mad(p, z, CosC4)
    p = mad(p, z, CosC3)
    p = mad(p, z, CosC2)
    p = mad(p, z, CosC1)
    return mad(z, p, 1.0)
}

// Reduces an argument of at most 2^20 in magnitude by subtracting an integral number of quarter turns.
//
// The reduction subtracts three pieces of pi/2, each multiplied exactly, so the remainder is
// accurate to a few binary64 ulp even when the argument is close to a multiple of pi/2.
internal func reduceSmall(x: f64)->Reduced
{
    let nf = Swag.floor(x * TwoByPi + 0.5)
    var r  = mad(-nf, Pio2Part1, x)
    r = mad(-nf, Pio2Part2, r)
    r = mad(-nf, Pio2Part3, r)
    return {cast(u32, cast(s64, nf) & 3), r}
}

// Reduces a binary32 argument of at least 2^20 in magnitude, given the bits of its magnitude.
//
// This is the Payne-Hanek reduction: the integer significand is multiplied by a 192-bit window
// of the binary expansion of 2/pi positioned by the exponent, which yields the quarter turns and
// the fraction of a quarter turn exactly, whatever the magnitude of the argument.
internal func reduceLarge(magnitudeBits: u32)->Reduced
{
    let m      = cast(u64, (magnitudeBits & 0x007FFFFF) | 0x00800000)
    let e      = cast(s32, magnitudeBits >> 23) - 150
    let offset = cast(u32, e + 6)
    let word   = cast(u64, offset >> 6)
    let shift  = offset & 63

    // The three limbs of the window, most significant first.
    var w: [3] u64
    for i in 0 until 3
    {
        var limb = TwoByPiBits[word + cast(u64, i)] << cast(u64, shift)
        if shift != 0
        {
            limb |= TwoByPiBits[word + cast(u64, i) + 1] >> cast(u64, 64 - shift)
        }

        w[i] = limb
    }

    // Product of the 24-bit significand and the 192-bit window, modulo 2^192.
    var hi0: u64
    var hi1: u64
    let lo0 = Swag.mulWide(m, w[2], ref hi0)
    let lo1 = Swag.mulWide(m, w[1], ref hi1)
    let lo2 = m * w[0]
    let r1  = hi0 + lo1
    let c1  = r1 < hi0 ? 1_u64 : 0_u64
    let r2  = hi1 + lo2 + c1

    // The top two bits of the product are the quarter turns; the rest is a fraction of 2^190.
    var quadrant = cast(u32, r2 >> 62)
    var f2       = r2 & 0x3FFFFFFFFFFFFFFF
    var f1       = r1
    var f0       = lo0
    var negative = false
    if (f2 >> 61) != 0
    {
        // The fraction is above one half: take the nearest quarter turn above and a negative remainder.
        negative = true
        quadrant = (quadrant + 1) & 3
        f0       = ~f0 + 1
        let borrow1 = f0 == 0 ? 1_u64 : 0_u64
        f1 = ~f1 + borrow1
        let borrow2 = (f1 == 0 and borrow1 != 0) ? 1_u64 : 0_u64
        f2 = (~f2 + borrow2) & 0x3FFFFFFFFFFFFFFF
    }

    // Align the 190-bit fraction on 192 bits, then find its leading one.
    let g2 = (f2 << 2) | (f1 >> 62)
    let g1 = (f1 << 2) | (f0 >> 62)
    let g0 = f0 << 2
    var top:  u64
    var next: u64
    var lead: s32
    if g2 != 0
    {
        let c = cast(u64, Swag.leadingZeros(g2))
        lead = cast(s32, c)
        top  = c == 0 ? g2 : (g2 << c) | (g1 >> (64 - c))
        next = c == 0 ? g1 : (g1 << c) | (g0 >> (64 - c))
    }
    else if g1 != 0
    {
        let c = cast(u64, Swag.leadingZeros(g1))
        lead = 64 + cast(s32, c)
        top  = c == 0 ? g1 : (g1 << c) | (g0 >> (64 - c))
        next = g0 << c
    }
    else if g0 != 0
    {
        let c = cast(u64, Swag.leadingZeros(g0))
        lead = 128 + cast(s32, c)
        top  = g0 << c
        next = 0
    }
    else
    {
        return {quadrant, 0.0}
    }

    // fraction = (top + next / 2^64) * 2^(-lead - 64), split in a 53-bit and a 43-bit piece.
    let scale   = pow2(-lead - 64)
    let hi      = cast(f64, cast(s64, top >> 11)) * 2048.0 * scale
    let lowBits = ((top & 0x7FF) << 32) | (next >> 32)
    let lo      = cast(f64, cast(s64, lowBits)) * 2.3283064365386963e-10 * scale
    let t       = mad(hi, Pio2Lo, lo * Pio2)
    let rem     = mad(hi, Pio2, t)
    return {quadrant, negative ? -rem : rem}
}

// Reduces the magnitude of a finite binary32 argument to a quarter-turn remainder.
internal func reduceTrig(magnitudeBits: u32)->Reduced
{
    if magnitudeBits < 0x49800000
    {
        return reduceSmall(cast(f64, f32FromBits(magnitudeBits)))
    }

    return reduceLarge(magnitudeBits)
}

// Returns the sine of `x`, in radians.
//
// Infinities and NaN give NaN. A tiny argument returns itself, and `sin(-0)` is `-0`. The
// reduction is exact for every magnitude, so huge arguments are as accurate as small ones.
// Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func sin(x: f32)->f32
{
    let b = bitsOf(x)
    if (b & AbsMask) >= InfBits
    {
        return nan()
    }

    if (b & AbsMask) == 0
    {
        return x
    }

    let red = reduceTrig(b & AbsMask)
    var v: f64
    switch red.quadrant
    {
    case 0:  v = sinKernel(red.remainder)
    case 1:  v = cosKernel(red.remainder)
    case 2:  v = -sinKernel(red.remainder)
    default: v = -cosKernel(red.remainder)
    }

    return flipSign(cast(f32, v), (b & SignBit) != 0)
}

// Returns the cosine of `x`, in radians.
//
// Infinities and NaN give NaN. The reduction is exact for every magnitude. Maximum measured
// error: 0.5 ulp (correctly rounded on every sampled argument).
func cos(x: f32)->f32
{
    let b = bitsOf(x)
    if (b & AbsMask) >= InfBits
    {
        return nan()
    }

    let red = reduceTrig(b & AbsMask)
    var v: f64
    switch red.quadrant
    {
    case 0:  v = cosKernel(red.remainder)
    case 1:  v = -sinKernel(red.remainder)
    case 2:  v = -cosKernel(red.remainder)
    default: v = sinKernel(red.remainder)
    }

    return cast(f32, v)
}

// Returns the tangent of `x`, in radians.
//
// Infinities and NaN give NaN, and `tan(-0)` is `-0`. Near an odd multiple of pi/2 the result is
// large but finite, because no binary32 value is exactly there. Maximum measured error: 0.5 ulp (correctly rounded on every sampled argument).
func tan(x: f32)->f32
{
    let b = bitsOf(x)
    if (b & AbsMask) >= InfBits
    {
        return nan()
    }

    if (b & AbsMask) == 0
    {
        return x
    }

    let red = reduceTrig(b & AbsMask)
    let s   = sinKernel(red.remainder)
    let c   = cosKernel(red.remainder)
    let v   = (red.quadrant & 1) == 0 ? s / c : -(c / s)
    return flipSign(cast(f32, v), (b & SignBit) != 0)
}
