#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the resolve of the multisampled scene color.
struct ResolvePush
{
    samples: u32     // Texture table entry of the pre-exposed linear radiance, premultiplied by the coverage in alpha.
}

// Resolves the multisampled scene color to one sample per pixel with tone-mapped weights.
//
// A box resolve averages radiance: one bright sample outweighs the others, so an edge between a bright and a dark surface keeps its
// staircase once tone mapped. Each covered sample is weighted by 1 / (1 + luma) instead (Karis 2014), which averages
// c / (1 + luma(c)), an invertible tone curve, and inverts it after: the edge ramps as it does on a display. Samples hold radiance
// premultiplied by coverage, so the weight of a sample is its coverage over the covered radiance, alpha / (alpha + luma);
// uncovered samples weigh nothing, and the coverage stays the plain average the output pass composites with.
#[Swag.Shader.Fragment]
func resolveScene(push: ResolvePush)->F32x4
{
    let texel   = cast(S32x2, Swag.Shader.fragmentPosition().xy)
    let samples = Swag.Shader.texture2DMultisampled(TableSet, TextureTable, push.samples)
    let count   = cast(s32, Swag.Shader.sampleCount(samples))
    var weighted: F32x4
    var coverage: f32
    for i in count
    {
        // An infinite sample would weigh zero and turn the sums into NaN: clamp to the largest half float.
        let value  = Swag.min(Swag.Shader.fetch(samples, texel, i), splat4(65504))
        let alpha  = clamp(value.w, 0.0_f32, 1.0_f32)
        let luma   = Swag.max(Swag.vecDot(value.xyz, Luminance), 0)
        let weight = alpha > 0 ? alpha / (alpha + luma) : 0.0_f32
        weighted += withAlpha(value.xyz, alpha) * weight
        coverage += alpha
    }

    coverage /= cast(f32, count)
    return weighted.w > 0 ? withAlpha(weighted.xyz / weighted.w * coverage, coverage) : splat4(0)
}
