#global internal
#global namespace DeviceShaders
#global #[Swag.StrictSafety]

using Swag, Core.Math.Simd

struct SolidVaryings
{
    #[Swag.ShaderField(.Position)]
    position: F32x4

    #[Swag.ShaderField(.Smooth, 0)]
    color: F32x4
}

struct RgbaPush
{
    transform: GeometryTransform
    mapping:   TextureMapping
    texture:   u32
    sampler:   u32
}

struct RgbaVaryings
{
    #[Swag.ShaderField(.Position)]
    position: F32x4

    #[Swag.ShaderField(.Smooth, 0)]
    color: F32x4

    #[Swag.ShaderField(.Smooth, 1)]
    uv: F32x2
}

#[Swag.Shader(.Vertex)]
func solidVertex(#[Swag.StageInput] vertex: PaintVertex, push: GeometryTransform)->SolidVaryings
{
    return {position: clipPosition(push, vertex.position), color: vertex.bgra.zyxw}
}

#[Swag.Shader(.Fragment)]
func solidFragment(input: SolidVaryings)->F32x4 => input.color

#[Swag.Shader(.Vertex)]
func rgbaVertex(#[Swag.StageInput] vertex: PaintVertex, push: RgbaPush)->RgbaVaryings
{
    return {
        position: clipPosition(push.transform, vertex.position),
        color: vertex.bgra.zyxw,
        uv: textureCoordinates(push.mapping, vertex.position)}
}

#[Swag.Shader(.Fragment)]
func rgbaFragment(input: RgbaVaryings, push: RgbaPush)->F32x4
{
    return input.color * sampleTexture(push.texture, push.sampler, input.uv)
}
