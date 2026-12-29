#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Returns the light that a blended surface reflects, with its coverage in W, in the low 24 bits of a word: three mantissas of five
// bits, the exponent that they share and four bits of coverage. The high byte still holds a visibility or a count.
func packTransparentEmission(emission: F32x4)->u32
{
    let peak     = Swag.max(emission.x, Swag.max(emission.y, emission.z))
    let exponent = clamp(Swag.ceil(Swag.log2(Swag.max(peak, 1.0 / 32768))), -15.0_f32, 16.0_f32)
    let mantissa = cast(U32x3, Swag.Shader.roundEven(clamp(emission.xyz * Swag.exp2(-exponent), splat3(0), splat3(1)) * 31))
    let coverage = cast(u32, Swag.Shader.roundEven(clamp(emission.w, 0.0_f32, 1.0_f32) * 15)) << 20

    // The exponent has no effect when the three mantissas are zero.
    let color = mantissa.x | (mantissa.y << 5) | (mantissa.z << 10)
    return color == 0 ? coverage : color | (cast(u32, exponent + 15) << 15) | coverage
}

// Returns the light and the coverage of [[packTransparentEmission]].
func unpackTransparentEmission(packed: u32)->F32x4
{
    let coverage = cast(f32, (packed >> 20) & 15) / 15
    if (packed & 0x7FFF) == 0
    {
        return [0, 0, 0, coverage]
    }

    let words: U32x3 = [packed & 31, (packed >> 5) & 31, (packed >> 10) & 31]
    let color        = cast(F32x3, words) * (Swag.exp2(cast(f32, (packed >> 15) & 31) - 15) / 31)
    return [color.x, color.y, color.z, coverage]
}
