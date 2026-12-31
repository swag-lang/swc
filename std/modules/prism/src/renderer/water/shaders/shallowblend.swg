#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

const ShallowBlendWidth = 2.2_f32

// Returns the simulated weight and its world-space XZ derivatives.
// Independent edge ramps meet smoothly at both the corners and the middle of narrow grids.
func shallowWaterBlend(uv, inverseExtent: F32x2)->F32x3
{
    let uvWidth = inverseExtent * ShallowBlendWidth
    let lower   = clamp(uv / uvWidth, splat2(0), splat2(1))
    let upper   = clamp((1 - uv) / uvWidth, splat2(0), splat2(1))
    let near    = lower * lower * (3 - 2 * lower)
    let far     = upper * upper * (3 - 2 * upper)
    let weight  = near * far
    let slope   = (lower * (1 - lower) * far - upper * (1 - upper) * near) * (6 / ShallowBlendWidth)
    return [weight.x * weight.y, slope * weight.yx]
}

// Differentiating the blend adds the displacement difference times the weight gradient.
func shallowWaterTangents(dx, dz, difference: F32x3, gradient: F32x2)->struct {x, z: F32x3}
{
    return {dx + difference * gradient.x, dz + difference * gradient.y}
}
