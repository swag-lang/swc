#global internal
#global namespace Shading

// A corner of a rectangle.
struct DebugRectVertex
{
    #[Swag.ShaderField(.Position)]
    position: F32x4

    #[Swag.ShaderField(.Flat)]
    color: F32x4

    #[Swag.ShaderField(.Flat)]
    world: F32x3

    #[Swag.ShaderField(.Flat)]
    fade:  f32
    local: F32x2

    #[Swag.ShaderField(.Flat)]
    box: F32x3     // Width, height and radius of the corners.
}

// Expands each rectangle record into a box that faces the screen, placed in pixels from its anchor, which lands on a pixel corner so
// that the edges stay sharp.
#[Swag.Shader(.Vertex)]
func placeRect(given: DebugPush)->DebugRectVertex
{
    let push     = ref given
    let vertex   = Swag.Gpu.vertexIndex()
    let index    = vertex / DebugRecordVertices
    let corner   = vertex - index * DebugRecordVertices
    let record   = debugRecord(push, index)
    let style    = debugStyle(push, index / DebugBlockRecords)
    let isScreen = isOnScreen(style)
    let world    = placeRecord(push, positionOf(record.place), isScreen)
    var result   = DebugRectVertex{position: DebugCulled, color: Swag.Gpu.unpackUnorm4x8(record.place.w), world: world, fade: style.fade}
    let clip     = anchorClip(push, world, isScreen)
    if not isScreen and clip.w < push.eye.w
    {
        return result
    }

    let box = cast #bit (F32x4, record.rest)
    result.local    = boxCorner(corner) * box.zw
    result.box      = [box.z, box.w, isScreen ? world.z : 0]
    result.position = offsetFromCorner(push, clip, box.xy + result.local)
    return result
}

// Fills a rectangle with its color.
#[Swag.Shader(.Fragment)]
func paintRect(vertex: DebugRectVertex, given: DebugPush)->F32x4
{
    let push = ref given
    var edge = 1.0_f32
    if vertex.box.z > 0
    {
        let halfSize = vertex.box.xy * 0.5
        let radius   = Swag.min(vertex.box.z, Swag.min(halfSize.x, halfSize.y))
        let delta    = Swag.abs(vertex.local - halfSize) - (halfSize - radius)
        let outside  = Swag.max(delta, splat2(0))
        let distance = Swag.sqrt(Swag.vecDot(outside, outside)) + Swag.min(Swag.max(delta.x, delta.y), 0) - radius
        edge = clamp(0.5 - distance, 0.0_f32, 1.0_f32)
    }

    return storedColor(push, vertex.color, distanceFade(push, edge, vertex.world, vertex.fade))
}
