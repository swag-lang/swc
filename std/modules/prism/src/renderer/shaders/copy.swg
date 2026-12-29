#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the transmission copy.
struct CopyPush
{
    background:      F32x4       // Linear background radiance under the uncovered samples, pre-exposed.
    source, sampler: u32         // Table entries of the resolved scene color.
    motion:          Sampled     // G-buffer motion for lit history, zero for transmission.
}

// Copies the resolved scene behind the glass into the source of transmission, the uncovered samples filled with the background
// radiance.
#[Swag.Shader.Fragment]
func copyScene(push: CopyPush)->F32x4
{
    let texel    = cast(S32x2, Swag.Shader.fragmentPosition().xy)
    let scene    = fetchTexel(push.source, texel)
    let coverage = clamp(scene.w, 0.0_f32, 1.0_f32)
    let color    = scene.xyz + push.background.xyz * (1 - coverage)
    if not push.motion.exists()
    {
        return withAlpha(color, coverage)
    }

    // Lit history does not need coverage. Average the light from view textures through the same mip and bilinear footprints as the
    // total radiance.
    return withAlpha(color, Swag.vecDot(color, Luminance) * push.motion.fetch(texel).w)
}
