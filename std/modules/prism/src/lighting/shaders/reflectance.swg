#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The reflectance of rough surfaces, which the light of the lamps, of the surroundings and of the traced rays share.

// Returns the light that a rough surface reflects from every direction, with several bounces between its facets.
//
// After Fdez-Aguera, "A Multiple-Scattering Microfacet Model for Real-Time Image Based Lighting" (2019). `fab` is what the table
// of the lobe gives at the cosine `nv` and the roughness of the surface, which already holds the Fresnel term of the grazing view.
func ggxReflectance(fab: F32x2, f0: F32x3, weight: f32)->F32x3
{
    let single = (f0 * fab.x + fab.y) * weight

    // What a single bounce loses, several of them give back.
    let lost = 1 - (fab.x + fab.y)
    let mean = (f0 + (1 - f0) / 21) * weight
    return single + single * mean * lost / (1 - mean * lost)
}

// Returns the density of the facets of a rough surface around the half vector, whose cosine to the normal is `nh`.
func distributionGgx(alpha, nh: f32)->f32
{
    // A square of alpha less one would lose the low bits that give the height of a mirror highlight.
    let cosine = Swag.min(nh, 1)
    let a      = cosine * alpha
    let d      = alpha / ((1 - cosine) * (1 + cosine) + a * a)
    return d * d / Pi
}

// Returns the part of the facets that both directions see, over four times the product of their cosines.
func visibilitySmith(alpha, nl, nv: f32)->f32
{
    let square = alpha * alpha
    let v      = nl * Swag.sqrt(nv * nv * (1 - square) + square)
    let l      = nv * Swag.sqrt(nl * nl * (1 - square) + square)
    let sum    = v + l
    return sum > 0 ? 0.5 / sum : 0
}
