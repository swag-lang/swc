#global internal
#global namespace DeviceShaders
#global #[Swag.StrictSafety]

using Swag, Core.Math.Simd

const DescriptorSet  = 0_u32
const TextureBinding = 0_u32
const SamplerBinding = 1_u32
const BufferBinding  = 2_u32

func textureAt(descriptor: u32)->*const Swag.Shader.Texture2D => Swag.Shader.texture2D(DescriptorSet, TextureBinding, descriptor)

func sampleTexture(texture, sampler: u32, at: F32x2)->F32x4
{
    return Swag.Shader.sample(textureAt(texture), Swag.Shader.sampler(DescriptorSet, SamplerBinding, sampler), at)
}

func saturateColor(value: F32x3)->F32x3
{
    const Black: F32x3 = [0, 0, 0]
    const White: F32x3 = [1, 1, 1]
    return Swag.min(Swag.max(value, Black), White)
}

func clampUnit(value: f32)->f32 => Swag.min(Swag.max(value, 0), 1)

func blendTexels(a, b, c, d: F32x4, fraction: F32x2)->F32x4
{
    let top    = a + (b - a) * fraction.x
    let bottom = c + (d - c) * fraction.x
    return top + (bottom - top) * fraction.y
}

private func fetchChroma(blue, red: *const Swag.Shader.Texture2D, place: S32x2)->F32x2
{
    return [Swag.Shader.fetch(blue, place).r, Swag.Shader.fetch(red, place).r]
}

func chromaAt(blue, red: *const Swag.Shader.Texture2D, place: S32x2, halfAxes: u32)->F32x2
{
    let halfWidth   = (halfAxes & 1) != 0
    let halfHeight  = (halfAxes & 2) != 0
    let near: S32x2 = [halfWidth ? place.x >> 1 : place.x, halfHeight ? place.y >> 1 : place.y]
    const Zero: S32x2 = [0, 0]
    let far         = Swag.min(Swag.max(near + (place & 1) * 2 - 1, Zero), Swag.Shader.extent(blue) - 1)
    let side: S32x2 = [halfWidth ? far.x : near.x, halfHeight ? far.y : near.y]

    // The nearest sample holds three quarters of the weight along each halved axis.
    let a = fetchChroma(blue, red, near)
    let b = fetchChroma(blue, red, [side.x, near.y])
    let c = fetchChroma(blue, red, [near.x, side.y])
    let d = fetchChroma(blue, red, side)
    return (a * 0.75 + b * 0.25) * 0.75 + (c * 0.75 + d * 0.25) * 0.25
}
