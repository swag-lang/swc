#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the resolve of the exact alpha layers.
struct AlphaResolvePush
{
    layers, weights, opticalDepth, sampler: u32
    region: U32x4     // First pixel, then the one after the last.
    size:   U32x2
}

// Covers only the pixels whose exact layer slots were cleared for this pass.
#[Swag.Shader.Vertex]
func coverAlphaRegion(push: AlphaResolvePush)->ScreenVertex
{
    let corner = squareCorner(Swag.Shader.vertexIndex())
    let first  = cast(F32x2, push.region.xy)
    let pixel  = first + (cast(F32x2, push.region.zw) - first) * corner
    let place  = pixel * (2 / cast(F32x2, push.size)) - 1
    return {position: [place.x, place.y, 0, 1]}
}

private func overAlphaLayer(key: u64, under: F32x4)->F32x4
{
    let color = unpackAlphaLayer(key)
    return withAlpha(color.xyz * color.w, color.w) + under * (1 - color.w)
}

// Composites the two nearest transparent samples of a pixel over the weighted tail of the others.
#[Swag.Shader.Fragment]
func resolveAlphaLayers(push: AlphaResolvePush)->F32x4
{
    let pixel  = cast(S32x2, Swag.Shader.fragmentPosition().xy)
    let texel  = cast(U32x2, pixel)
    let layers = bufferAt!{AlphaLayers}(push.layers)[texel.y * push.size.x + texel.x]
    if layers.nearest == EmptyAlphaLayer
    {
        Swag.Shader.discardFragment()
    }

    var under: F32x4
    if layers.second != EmptyAlphaLayer
    {
        let opticalDepth = fetchTexel(push.opticalDepth, pixel).x
        if opticalDepth > 0
        {
            // Normalize the accumulated sum before limiting the resolved HDR color.
            let weights = fetchTexel(push.weights, pixel)
            let alpha   = 1 - Swag.exp(-opticalDepth)
            let color   = Swag.min(weights.xyz / Swag.max(weights.w, 1e-8), splat3(65504))
            under = withAlpha(color * alpha, alpha)
        }

        under = overAlphaLayer(layers.second, under)
    }

    return overAlphaLayer(layers.nearest, under)
}
