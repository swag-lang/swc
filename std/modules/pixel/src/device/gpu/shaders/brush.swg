#global internal
#global namespace DeviceShaders
#global #[Swag.StrictSafety]

using Swag, Core.Math.Simd

enum MaskMode: u32
{
    None
    Cut
    Write
}

enum PaintOutput: u32
{
    Straight
    Copy
    Premultiply
}

struct BrushPush
{
    transform:  GeometryTransform
    mapping:    TextureMapping
    texture:    u32
    sampler:    u32
    dataBuffer: u32
    dataIndex:  u32
    source:     BrushSource
    mask:       u32
    maskMode:   MaskMode
    output:     PaintOutput
}

struct BrushVaryings
{
    #[Swag.ShaderField(.Position)]
    position: F32x4

    #[Swag.ShaderField(.Smooth, 0)]
    color: F32x4

    #[Swag.ShaderField(.Smooth, 1)]
    uv: F32x2

    #[Swag.ShaderField(.Smooth, 2)]
    path: F32x2
}

func sampleHatch(push: BrushPush, uv: F32x2)->F32x4
{
    let at   = cast(S32x2, Swag.floor(uv))
    let bit  = cast(u32, (at.y & 7) * 8 + (at.x & 7))
    let row  = bit < 32 ? push.dataBuffer : push.dataIndex
    let mask = cast(f32, (row >> (bit & 31)) & 1)
    return [mask, mask, mask, mask]
}

func sampleBrush(push: BrushPush, path, uv: F32x2)->F32x4
{
    switch push.source
    {
    case .Solid:                     return [1, 1, 1, 1]
    case .Hatch:                     return sampleHatch(push, uv)
    case .Texture, .GrayTexture:     return swizzleBc4(sampleTexture(push.texture, push.sampler, uv), push.source == .GrayTexture)
    case .AtlasRect, .GrayAtlasRect: return swizzleBc4(sampleAtlasRect(push.texture, push.sampler, push.dataBuffer, push.dataIndex, uv), push.source == .GrayAtlasRect)
    default:                         return sampleGradient(push.dataBuffer, push.dataIndex, push.source, path)
    }
}

func finishPaint(push: BrushPush, color: F32x4)->F32x4
{
    var value = color
    if push.maskMode == .Write
    {
        return [value.w, value.w, value.w, value.w]
    }

    if push.maskMode == .Cut
    {
        let clip = Swag.Gpu.fetch(textureAt(push.mask), cast(S32x2, Swag.Gpu.fragmentPosition().xy)).r
        if push.output == .Copy
        {
            if clip < 0.5
            {
                Swag.Gpu.discardFragment()
            }
        }
        else
        {
            value.w *= clip
        }
    }

    if push.output == .Premultiply
    {
        return [value.rgb * value.w, value.w]
    }

    return value
}

#[Swag.Shader(.Vertex)]
func brushVertex(#[Swag.StageInput] vertex: PaintVertex, push: BrushPush)->BrushVaryings
{
    return {
        position: clipPosition(push.transform, vertex.position),
        color: vertex.bgra.zyxw,
        uv: textureCoordinates(push.mapping, vertex.position),
        path: vertex.position}
}

#[Swag.Shader(.Fragment)]
func brushFragment(input: BrushVaryings, push: BrushPush)->F32x4
{
    return finishPaint(push, input.color * sampleBrush(push, input.path, input.uv))
}
