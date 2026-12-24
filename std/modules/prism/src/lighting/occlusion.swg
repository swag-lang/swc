#global internal

using Core, Core.Math

// The closed forms of ground-truth ambient and specular occlusion (Jimenez et al. 2016), as the
// screen-space passes (`renderer/shaders/gtao.comp`) and the material functions
// (`renderer/shaders/material.glsl`) evaluate them, kept on the CPU as their reference.
struct AmbientOcclusion {}

impl AmbientOcclusion
{
    // Returns the cosine-weighted visibility of one slice of the hemisphere, between the horizon
    // angles `h0` and `h1` measured from the view direction, for a normal at angle `normalAngle`
    // from the view direction in the slice plane, its projection onto the plane `projectedLength`
    // long. Each horizon is first clamped to the hemisphere of the projected normal.
    func sliceVisibility(normalAngle, h0, h1, projectedLength: f32)->f32
    {
        let halfPi  = Math.ConstF32.Pi * 0.5
        let low     = normalAngle + Math.clamp(h0 - normalAngle, -halfPi, halfPi)
        let high    = normalAngle + Math.clamp(h1 - normalAngle, -halfPi, halfPi)
        let cosN    = Math.cos(normalAngle)
        let sinN    = Math.sin(normalAngle)
        let arcLow  = (cosN + 2 * low * sinN - Math.cos(2 * low - normalAngle)) * 0.25
        let arcHigh = (cosN + 2 * high * sinN - Math.cos(2 * high - normalAngle)) * 0.25
        return projectedLength * (arcLow + arcHigh)
    }

    // Returns the visibility with the light that bounces inside occluded crevices added back, for
    // a surface of diffuse albedo `albedo` (the cubic fit of Jimenez et al. 2016).
    func multiBounce(visibility, albedo: f32)->f32
    {
        let a = 2.0404 * albedo - 0.3324
        let b = -4.7951 * albedo + 0.6417
        let c = 2.7552 * albedo + 0.6903
        return Math.max(visibility, ((visibility * a + b) * visibility + c) * visibility)
    }

    // Returns the share of a specular lobe left visible by the cone of visibility around a bent
    // normal: the cone's aperture is `asin(sqrt(visibility))`, the lobe's follows `alphaRoughness`,
    // and `cosDistance` is the cosine between the bent normal and the reflection direction. The
    // spherical caps intersect as Oat and Sander approximate it.
    func specular(cosDistance, visibility, alphaRoughness: f32)->f32
    {
        let cosVisible  = Math.sqrt(Math.clamp(1 - visibility, 0, 1))
        let cosSpecular = Math.exp2(-3.32193 * alphaRoughness * alphaRoughness)
        let r0          = Math.acos(cosVisible)
        let r1          = Math.acos(cosSpecular)
        let d           = Math.acos(Math.clamp(cosDistance, -1, 1))
        let inner       = 1 - Math.max(cosVisible, cosSpecular)
        var area: f32
        if Math.min(r0, r1) <= Math.max(r0, r1) - d
        {
            area = inner
        }
        else if r0 + r1 > d
        {
            let delta = Math.abs(r0 - r1)
            let x     = 1 - Math.clamp((d - delta) / Math.max(r0 + r1 - delta, 1e-4), 0, 1)
            area = x * x * (3 - 2 * x) * inner
        }

        return Math.clamp(area / Math.max(1 - cosSpecular, 1e-4), 0, 1)
    }
}
