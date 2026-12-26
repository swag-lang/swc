#global internal
#global namespace Shading

// A corner of the square that draws a point.
struct DebugPointVertex
{
    #[Swag.ShaderField(.Position)]
    position: F32x4
    local:    F32x2     // Position from the center of the point, in pixels.

    #[Swag.ShaderField(.Flat)]
    color: F32x4

    #[Swag.ShaderField(.Flat)]
    world: F32x3

    #[Swag.ShaderField(.Flat)]
    size: f32

    #[Swag.ShaderField(.Flat)]
    shape: u32

    #[Swag.ShaderField(.Flat)]
    fade: f32
}

// Expands each point record into a square that faces the screen, as many pixels across as the record says.
#[Swag.Shader(.Vertex)]
func placePoint(given: DebugPush)->DebugPointVertex
{
    let push     = ref given
    let vertex   = Swag.Gpu.vertexIndex()
    let index    = vertex / DebugRecordVertices
    let corner   = vertex - index * DebugRecordVertices
    let record   = debugRecord(push, index)
    let style    = debugStyle(push, index / DebugBlockRecords)
    let isScreen = isOnScreen(style)
    let world    = placeRecord(push, positionOf(record.place), isScreen)
    let size     = Swag.max(cast #bit (f32, record.rest.w), 1)
    var result   = DebugPointVertex{position: DebugCulled,
                                    color: Swag.Gpu.unpackUnorm4x8(record.place.w),
                                    world: world,
                                    size: size,
                                    shape: cast(u32, cast #bit (f32, record.rest.x)),
                                    fade: style.fade}
    let clip = anchorClip(push, world, isScreen)
    if not isScreen and clip.w < push.eye.w
    {
        return result
    }

    // The corners have a pixel for the antialiased edge.
    let extent = size + 2
    result.local    = boxCorner(corner) * extent - extent * 0.5
    result.position = movedClip(clip, result.local / (push.viewport.xy * 0.5))
    return result
}

// Covers the shape of a point, with an antialiased edge.
#[Swag.Shader(.Fragment)]
func paintPoint(vertex: DebugPointVertex, given: DebugPush)->F32x4
{
    // Signed distance to the edge of the shape, in pixels, negative inside.
    let push   = ref given
    let radius = vertex.size * 0.5
    let away   = Swag.abs(vertex.local)
    var edge: f32
    switch vertex.shape
    {
    case 1:  edge = Swag.sqrt(Swag.vecDot(away, away)) - radius
    case 2:  edge = Swag.abs(Swag.sqrt(Swag.vecDot(away, away)) - radius * 0.75) - Swag.max(radius * 0.25, 0.75)
    case 3:  edge = (away.x + away.y - radius) * 0.70710678
    default: edge = Swag.max(away.x, away.y) - radius
    }

    return storedColor(push, vertex.color, distanceFade(push, clamp(0.5 - edge, 0.0_f32, 1.0_f32), vertex.world, vertex.fade))
}
