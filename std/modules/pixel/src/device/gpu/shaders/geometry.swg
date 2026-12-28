#global internal
#global namespace DeviceShaders
#global #[Swag.StrictSafety]

using Swag, Core.Math.Simd

// Maps a top-left path-space position to clip space for a positive-height viewport.
struct GeometryTransform
{
    axisX:  F32x2
    axisY:  F32x2
    offset: F32x2
}

// An affine mapping from the path space of the painter to the coordinates of a texture.
struct TextureMapping
{
    scale:  F32x2
    offset: F32x2
}

// The common attributes of the painter's packed vertex. The texture atlas and coverage
// attributes are only read by stages that use them.
struct PaintVertex
{
    #[Swag.ShaderField(.Smooth, 0)]
    position: F32x2

    #[Swag.ShaderField(.Smooth, 2)]
    bgra: F32x4
}

func clipPosition(transform: GeometryTransform, position: F32x2)->F32x4
{
    let xy = transform.axisX * position.x + transform.axisY * position.y + transform.offset
    return [xy, 0, 1]
}

func textureCoordinates(mapping: TextureMapping, position: F32x2)->F32x2
{
    return position * mapping.scale + mapping.offset
}
