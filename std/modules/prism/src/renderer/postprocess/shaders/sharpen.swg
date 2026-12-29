#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the sharpening pass.
struct SharpenPush
{
    settings:        F32x4     // Sharpening strength in X, from 0 for none to 1.
    source, sampler: u32       // Table entries of the scene color it sharpens.
}

private func peak(c: F32x3)->f32 => Swag.max(c.x, Swag.max(c.y, c.z))

private func compress(c: F32x3)->F32x3 => c / (1 + peak(c))

// Robust contrast-adaptive sharpening of the upscaled or anti-aliased scene color (the RCAS of AMD FidelityFX Super Resolution).
//
// Each texel is sharpened by a negative lobe of its four neighbors, scaled by the requested strength
// but limited by the local extrema to reduce ringing at high-contrast edges. Flat regions stay flat. The scene color is linear
// radiance of any range: the filter works on it mapped into the unit range by a reversible curve and maps the result back.
// Compare the neighbors at the center's coverage so a change of silhouette does not pull the color of the surface.
func sharpenColor(source: Sampled, place, last: S32x2, texel: F32x4, strength: f32)->F32x3
{
    // Up, left, right and down, in this order in the sums.
    const Neighbors: [4] S32x2 = [[0, -1], [-1, 0], [1, 0], [0, 1]]
    let center   = Swag.max(texel.xyz, splat3(0))
    let coverage = Swag.min(texel.w, 1)
    var near: [4] F32x3
    for i in 4
    {
        let sample  = source.fetch(clamp(place + Neighbors[i], cast(S32x2, [0, 0]), last))
        let missing = 1 - clamp(sample.w, 0.0_f32, 1.0_f32)
        let matched = sample.xyz * coverage + center * missing
        near[i] = compress(Swag.max(matched, splat3(0)))
    }

    let scale  = 1 + peak(center)
    let c      = center / scale

    // Include the center in the bounds: a bright impulse or dark hole may already be outside the range of all four neighbors.
    const Limit = 0.25_f32 - 1.0 / 16.0
    let low     = Swag.min(Swag.min(near[0], near[1]), Swag.min(near[2], near[3]))
    let high    = Swag.max(Swag.max(near[0], near[1]), Swag.max(near[2], near[3]))
    let hitLow  = Swag.min(low, c) / Swag.max(high * 4, splat3(1e-5))
    let hitHigh = (1 - Swag.max(high, c)) / Swag.min(low * 4 - 4, splat3(-1e-5))
    let lobe    = Swag.max(-Limit, Swag.min(peak(Swag.max(-hitLow, hitHigh)), 0)) * strength

    // Evaluate the correction relative to the original center. Scaling both sides of the inverse curve by (1 + peak) keeps a flat HDR
    // field exact even near the half-float limit, where 1 - compress(c) loses precision.
    let detail    = (near[0] + near[1]) + (near[2] + near[3]) - c * 4
    let sharpened = Swag.max(center + detail * (scale * lobe / (4 * lobe + 1)), splat3(0))
    let divisor   = Swag.max(scale - peak(sharpened), scale / 65505)
    return sharpened / divisor
}

// Draws sharpened scene color into the output target. At zero strength this seeds the output overlays.
#[Swag.Shader.Fragment]
func sharpenScene(push: SharpenPush)->F32x4
{
    let place    = cast(S32x2, Swag.Shader.fragmentPosition().xy)
    let source   = Sampled{push.source}
    let texel    = source.fetch(place)
    let strength = clamp(push.settings.x, 0.0_f32, 1.0_f32)
    if strength <= 0 or texel.w <= 0
    {
        return texel
    }

    let last = Swag.Shader.extent(textureAt(push.source)) - 1
    return withAlpha(sharpenColor(source, place, last, texel, strength), texel.w)
}
