#global #[Swag.StrictSafety]
#global internal
#global namespace DeviceShaders

using Swag, Core.Math.Simd

enum AtlasFilter: u32
{
    Nearest
    Linear
    Sharp
}

struct AtlasData
{
    bounds:      F32x4
    textureSize: F32x2
    filter:      AtlasFilter
    bottomUp:    u32
}

private func atlasUv(data: AtlasData, place: F32x2)->F32x2
{
    let uv = (place + 0.5) / data.textureSize
    return [uv.x, data.bottomUp != 0 ? 1 - uv.y : uv.y]
}

func sampleAtlasRect(texture, sampler, buffer, index: u32, mapping: F32x2)->F32x4
{
    let rects = Swag.Shader.readBuffer!{AtlasData}(DescriptorSet, BufferBinding, buffer)
    var data: AtlasData
    #[Swag.Trusted("The index is the rank of the atlas brush in the replay, and 'preparePaintData' writes one record for each in that order")]
    {
        data = rects[index]
    }

    let low   = data.bounds.xy
    let high  = data.bounds.zw
    const One:  F32x2 = [1, 1]
    const Zero: F32x2 = [0, 0]

    // Convert destination-relative coordinates to the included source texels.
    let extent = Swag.max(high - low + 1, One)
    let place  = low + Swag.min(Swag.max(mapping, Zero), One) * extent - 0.5
    if data.filter == .Nearest
    {
        let texel = Swag.min(Swag.max(Swag.floor(place + 0.5), low), high)
        return sampleTexture(texture, sampler, atlasUv(data, texel))
    }

    let point = Swag.min(Swag.max(place, low), high)
    if data.filter == .Linear
    {
        // Clamping to texel centers lets the sampler filter once without crossing the cell edge.
        return sampleTexture(texture, sampler, atlasUv(data, point))
    }

    // One device pixel of smoothing per texel edge at fractional scales.
    const DerivativeFloor: F32x2 = [0.0001, 0.0001]
    let first  = Swag.min(Swag.max(Swag.floor(point), low), high)
    let last   = Swag.min(Swag.max(first + 1, low), high)
    let width  = Swag.min(Swag.max(Swag.Shader.fwidth(point), DerivativeFloor), One)
    let weight = Swag.min(Swag.max((point - first - 0.5) / width + 0.5, Zero), One)
    let a      = sampleTexture(texture, sampler, atlasUv(data, first))
    let b      = sampleTexture(texture, sampler, atlasUv(data, [last.x, first.y]))
    let c      = sampleTexture(texture, sampler, atlasUv(data, [first.x, last.y]))
    let d      = sampleTexture(texture, sampler, atlasUv(data, last))
    return blendTexels(a, b, c, d, weight)
}
