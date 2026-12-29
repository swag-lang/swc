#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct TerrainMorphPush
{
    parent, parentPaint, child, childPaint, vertices, paint: u32
    quads, quadrant: u32
    share: f32
}

// The nested grid meets either a parent vertex or the midpoint of a parent edge.
// The middle of a parent quad belongs to its (b, c) diagonal, as in the cook.
private func terrainParentEdge(quads, quadrant, x, z: u32)->U32x2
{
    let halfX = (quadrant & 1) * quads + x
    let halfZ = (quadrant >> 1) * quads + z
    let side  = quads + 1
    let a     = (halfZ >> 1) * side + (halfX >> 1)
    let right = halfX & 1
    let down  = (halfZ & 1) * side
    return [a + right, a + down]
}

#[Swag.Shader.Compute(64)]
func morphTerrain(push: TerrainMorphPush)
{
    let index = Swag.Shader.globalInvocationId().x
    let side  = push.quads + 1
    let grid  = side * side
    if index >= grid + side * 4
    {
        return
    }

    let child = bufferAt!{F32x4}(push.child)
    var a = child[index * 3]
    var b = child[index * 3 + 1]
    var tangent = child[index * 3 + 2]
    var paint   = bufferAt!{F32x4}(push.childPaint)[index]
    if index < grid
    {
        let edge   = terrainParentEdge(push.quads, push.quadrant, index % side, index / side)
        let parent = bufferAt!{F32x4}(push.parent)
        let paints = bufferAt!{F32x4}(push.parentPaint)
        let fromA  = parent[edge.x * 3] * 0.5 + parent[edge.y * 3] * 0.5
        let fromB  = parent[edge.x * 3 + 1] * 0.5 + parent[edge.y * 3 + 1] * 0.5
        let fromT  = parent[edge.x * 3 + 2] * 0.5 + parent[edge.y * 3 + 2] * 0.5
        let fromP  = paints[edge.x] * 0.5 + paints[edge.y] * 0.5
        let coarse = 1 - push.share

        // Keep the child's local XZ and tile UV phase. The cooked skirts stay below
        // both surfaces and close edges while neighboring groups move independently.
        a.y      = fromA.y * coarse + a.y * push.share
        a.w      = fromA.w * coarse + a.w * push.share
        b.x      = fromB.x * coarse + b.x * push.share
        b.y      = fromB.y * coarse + b.y * push.share
        tangent  = fromT * coarse + tangent * push.share
        paint    = fromP * coarse + paint * push.share
    }

    let target = writableAt!{F32x4}(push.vertices)
    target[index * 3]     = a
    target[index * 3 + 1] = b
    target[index * 3 + 2] = tangent
    writableAt!{F32x4}(push.paint)[index] = paint
}
