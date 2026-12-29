#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// A vertex of a face of a shape.
struct DebugFaceVertex
{
    #[Swag.Shader.Position]
    position: F32x4

    #[Swag.Shader.Flat]
    color: F32x4
    world: F32x3

    #[Swag.Shader.Flat]
    fade: f32
}

// Places the faces of a shape, each shaded flat by how much it faces the camera; the shape is the instance, its faces three vertices
// each.
#[Swag.Shader.Vertex]
func placeShapeFace(given: DebugPush)->DebugFaceVertex
{
    // Light of a face seen edge on, and of a face seen straight on.
    const EdgeLight = 0.35_f32
    const FullLight = 1.0_f32
    let push     = ref given
    let vertex   = Swag.Shader.vertexIndex()
    let corner   = vertex % 3
    let first    = vertex - corner
    let index    = Swag.Shader.instanceIndex()
    let shape    = debugShape(push, index)
    let style    = debugStyle(push, index / DebugBlockShapes)
    let isScreen = isOnScreen(style)
    let faces    = bufferAt!{F32x4}(push.vertices)
    let a        = placeRecord(push, placeByRows(shape.rows, faces[first].xyz), isScreen)
    let b        = placeRecord(push, placeByRows(shape.rows, faces[first + 1].xyz), isScreen)
    let c        = placeRecord(push, placeByRows(shape.rows, faces[first + 2].xyz), isScreen)
    let world    = corner == 0 ? a : corner == 1 ? b : c

    // Both sides of a face are lit alike: shapes are not closed once a transform flattens them.
    let normal = Swag.vecCross(b - a, c - a)
    let size   = Swag.vecDot(normal, normal)
    var light  = FullLight
    if not isScreen and size > 1e-24
    {
        let toEye = normalize(push.eye.xyz - (a + b + c) / 3)
        light = mix(EdgeLight, FullLight, Swag.abs(Swag.vecDot(normalize(normal), toEye)))
    }

    let color = Swag.Shader.unpackUnorm4x8(shape.color)
    return {position: anchorClip(push, world, isScreen), color: withAlpha(color.xyz * light, color.w), world: world, fade: style.fade}
}

// Covers the faces of a shape with their shaded color.
#[Swag.Shader.Fragment]
func paintFace(vertex: DebugFaceVertex, given: DebugPush)->F32x4
{
    let push = ref given
    return storedColor(push, vertex.color, distanceFade(push, 1, vertex.world, vertex.fade))
}
