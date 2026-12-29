#global #[Swag.StrictSafety]
#global internal
#global namespace SoftGpu

using Core, Core.Math

// Reinterprets the bits of a 32-bit float.
union FloatBits
{
    f: f32
    u: u32
}

// Returns the bit pattern of `value`.
#[Swag.Inline]
func floatBits(value: f32)->u32
{
    var bits: FloatBits
    bits.f = value
    return bits.u
}

// Returns the float whose bit pattern is `value`.
#[Swag.Inline]
func bitsFloat(value: u32)->f32
{
    var bits: FloatBits
    bits.u = value
    return bits.f
}

// Returns whether `value` is neither a NaN nor an infinity, by its exponent bits.
#[Swag.Inline]
func isFinite(value: f32)->bool => (floatBits(value) & 0x7F800000) != 0x7F800000

// Rounds `value` to the nearest integer, ties to even. The magnitude must be below 2^62.
//
// Only comparisons and exact subtractions are used, so no rounding mode of the host matters.
func roundEven(value: f32)->s64
{
    let whole = cast(s64, value)
    let rest  = value - cast(f32, whole)
    if rest > 0.5 or (rest == 0.5 and (whole & 1) != 0)
    {
        return whole + 1
    }

    if rest < -0.5 or (rest == -0.5 and (whole & 1) != 0)
    {
        return whole - 1
    }

    return whole
}

// Converts a window coordinate in pixels to 24.8 fixed point, ties to even.
#[Swag.Inline]
func toFixed(value: f32)->s64 => roundEven(value * 256.0)
