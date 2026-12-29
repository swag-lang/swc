#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// A corner of the quad that draws a line.
struct DebugLineVertex
{
    #[Swag.Shader.Position]
    position: F32x4
    color:    F32x4
    world:    F32x3

    #[Swag.Shader.Linear]
    across: f32     // Signed distance from the middle of the line, in pixels.

    #[Swag.Shader.Flat]
    width: f32

    #[Swag.Shader.Flat]
    fade: f32
}

// Returns corner `corner` of the quad that draws the line from `first` to `last`, `width` pixels wide, facing the screen, from
// the part of the line in front of the camera.
private func expandLine(push: *const DebugPush, first, last: F32x3, color: u32, width: f32, style: DebugStyle, corner: u32)->DebugLineVertex
{
    var result = DebugLineVertex{position: DebugCulled, world: first, color: Swag.Shader.unpackUnorm4x8(color), width: width, fade: style.fade}

    // Clip W is the view depth: the segment keeps what lies past the clip depth.
    let isScreen = isOnScreen(style)
    let near     = isScreen ? 0 : push.eye.w
    var a        = first
    var b        = last
    var clipA    = anchorClip(push, a, isScreen)
    var clipB    = anchorClip(push, b, isScreen)
    if clipA.w < near and clipB.w < near
    {
        return result
    }

    if clipA.w < near
    {
        let t = (near - clipA.w) / (clipB.w - clipA.w)
        clipA = mix(clipA, clipB, t)
        a     = mix(a, b, t)
    }
    else if clipB.w < near
    {
        let t = (near - clipB.w) / (clipA.w - clipB.w)
        clipB = mix(clipB, clipA, t)
        b     = mix(b, a, t)
    }

    let halfSize         = push.viewport.xy * 0.5
    let along            = clipB.xy / clipB.w * halfSize - clipA.xy / clipA.w * halfSize
    let length           = Swag.sqrt(Swag.vecDot(along, along))
    let direction: F32x2 = length > 1e-4 ? along / length : cast(F32x2, [1, 0])
    let normal:    F32x2 = [-direction.y, direction.x]

    // Corners: a-, b-, b+, a-, b+, a+. The sides keep a pixel for the antialiased edge, and the ends reach half the width past the
    // points, so lines that meet leave no gap.
    let isLast = corner == 1 or corner == 2 or corner == 4
    let side   = corner == 2 or corner == 4 or corner == 5 ? 1.0_f32 : -1.0
    let cap    = Swag.max(width, 1) * 0.5
    let across = side * (cap + 1)
    let offset = normal * across + direction * (isLast ? cap : -cap)
    result.position = movedClip(isLast ? clipB : clipA, offset / halfSize)
    result.world    = isLast ? b : a
    result.across   = across
    return result
}

// Expands each line record into a quad that faces the screen, as wide in pixels as the record says, from the part of the segment in
// front of the camera.
#[Swag.Shader.Vertex]
func placeLine(given: DebugPush)->DebugLineVertex
{
    let push    = ref given
    let vertex  = Swag.Shader.vertexIndex()
    let segment = vertex / DebugRecordVertices
    let record  = debugRecord(push, segment)
    let style   = debugStyle(push, segment / DebugBlockRecords)
    let place   = isOnScreen(style)
    let first   = placeRecord(push, positionOf(record.place), place)
    let last    = placeRecord(push, positionOf(record.rest), place)
    let width   = Swag.max(cast #bit (f32, record.rest.w), 0)
    return expandLine(push, first, last, record.place.w, width, style, vertex - segment * DebugRecordVertices)
}

// Expands each edge of a shape into a line, as the line records do: the shape is the instance, its edges the six vertices of each of
// their quads.
#[Swag.Shader.Vertex]
func placeShapeEdge(given: DebugPush)->DebugLineVertex
{
    let push   = ref given
    let vertex = Swag.Shader.vertexIndex()
    let edge   = vertex / DebugRecordVertices
    let index  = Swag.Shader.instanceIndex()
    let shape  = debugShape(push, index)
    let style  = debugStyle(push, index / DebugBlockShapes)
    let place  = isOnScreen(style)
    let edges  = bufferAt!{F32x4}(push.edges)
    let first  = placeRecord(push, placeByRows(shape.rows, edges[edge * 2].xyz), place)
    let last   = placeRecord(push, placeByRows(shape.rows, edges[edge * 2 + 1].xyz), place)
    return expandLine(push, first, last, shape.color, Swag.max(shape.width, 0), style, vertex - edge * DebugRecordVertices)
}

// Covers the pixels within half the width of a line, with an antialiased edge.
#[Swag.Shader.Fragment]
func paintLine(vertex: DebugLineVertex, given: DebugPush)->F32x4
{
    // Lines thinner than a pixel cover one pixel, dimmed by their width.
    let push     = ref given
    let coverage = clamp(Swag.max(vertex.width, 1) * 0.5 + 0.5 - Swag.abs(vertex.across), 0.0_f32, 1.0_f32) * Swag.min(vertex.width, 1)
    return storedColor(push, vertex.color, distanceFade(push, coverage, vertex.world, vertex.fade))
}
