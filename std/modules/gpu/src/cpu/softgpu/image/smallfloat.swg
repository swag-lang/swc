#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global internal

using Core

// Small unsigned floats: five exponent bits with bias 15 and a mantissa of `mantissaBits`.
//
// The 16-bit half float, the 11-bit and the 10-bit floats of packed HDR color share this shape;
// the sign of a half float is handled by its caller.

// Converts the magnitude of a float to a small float, rounding to nearest even.
//
// `magnitudeBits` is the bit pattern of an `f32` with its sign cleared. A magnitude beyond the
// largest finite value, rounding included, becomes infinity; a NaN keeps a set top mantissa bit.
func encodeSmallFloat(magnitudeBits: u32, mantissaBits: u32)->u32
{
    let infinity = cast(u32, 0x1F) << mantissaBits
    let exponent = magnitudeBits >> 23
    let mantissa = magnitudeBits & 0x7FFFFF
    if exponent == 255
    {
        return mantissa != 0 ? infinity | (cast(u32, 1) << (mantissaBits - 1)) : infinity
    }

    let e = cast(s32, exponent) - 127
    if e > 15
    {
        return infinity
    }

    if e >= -14
    {
        let dropped = 23 - mantissaBits
        var result  = (cast(u32, e + 15) << mantissaBits) | (mantissa >> dropped)
        let rest    = mantissa & ((cast(u32, 1) << dropped) - 1)
        let half    = cast(u32, 1) << (dropped - 1)
        if rest > half or (rest == half and (result & 1) != 0)
        {
            result += 1
        }

        return result
    }

    // Subnormal: the significand shifts right until its unit is the smallest step.
    let shift = 9 - cast(s32, mantissaBits) - e
    if shift > 24
    {
        return 0
    }

    let full   = mantissa | 0x800000
    var result = full >> cast(u32, shift)
    let rest   = full & ((cast(u32, 1) << cast(u32, shift)) - 1)
    let half   = cast(u32, 1) << cast(u32, shift - 1)
    if rest > half or (rest == half and (result & 1) != 0)
    {
        result += 1
    }

    return result
}

// Converts a small float, given without its sign bit, to the `f32` of the same value.
func decodeSmallFloat(bits: u32, mantissaBits: u32)->f32
{
    let exponent = bits >> mantissaBits
    let mantissa = bits & ((cast(u32, 1) << mantissaBits) - 1)
    if exponent == 0
    {
        let unit = cast #bit (f32, cast(u32, 127 - 14 - cast(s32, mantissaBits)) << 23)
        return cast(f32, mantissa) * unit
    }

    if exponent == 31
    {
        return cast #bit (f32, 0x7F800000 | (mantissa << (23 - mantissaBits)))
    }

    return cast #bit (f32, ((exponent + 112) << 23) | (mantissa << (23 - mantissaBits)))
}

// Converts a float to a packed HDR channel of `mantissaBits`: negative values and NaN become
// zero and everything above the largest finite value, infinity included, saturates to it.
func encodePackedChannel(value: f32, mantissaBits: u32)->u32
{
    if Math.isNaN(value) or value <= 0
    {
        return 0
    }

    let largest = (cast(u32, 0x1F) << mantissaBits) - 1
    let encoded = encodeSmallFloat(cast #bit (u32, value), mantissaBits)
    return encoded > largest ? largest : encoded
}
