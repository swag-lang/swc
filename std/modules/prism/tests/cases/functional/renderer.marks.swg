#global private

using Core, Core.Math

// Returns a node at the origin with a square of side two facing the camera, and one with a vertical
// line half a unit in front of it or behind it.
func lineAndSquare(depth: f32)->Scene
{
    var result: #returntype
    result.materials.add(Material{baseColor: {1, 0, 0, 1}, unlit: true})
    result.materials.add(Material{baseColor: {0, 0, 1, 1}, unlit: true})
    result.materials.add(Material{baseColor: {0, 1, 0, 1}, unlit: true})
    result.variants.add("green")
    var parts: Array!{Primitive}
    var square = primitiveOf(0)
    addQuad(ref square, {-1, -1, 0}, {2, 0, 0}, {0, 2, 0})
    parts.add(#move square)
    placeMesh(ref result, #move parts)

    var mesh: Mesh
    var line = linesOf([Vector3{0, -0.8, 0}, Vector3{0, 0.8, 0}], [0_u32, 1], 1)
    line.size = 4
    line.variants.add({0, 2})
    mesh.marks.add(#move line)
    result.meshes.add(#move mesh)
    result.nodes.add(Node{mesh: 1, translation: {0, 0, depth}})
    result.roots.add(1)
    return result
}

// Returns the camera that sees the square of `lineAndSquare` from three units away.
func front()->OrbitCamera => OrbitCamera{distance: 3, yaw: Angle.fromDegrees(0), pitch: Angle.fromDegrees(0)}

// Reports whether channel `channel` is the strongest at the center of a frame of `world`.
func centerIs(rig: *GoldenRig, world: *const RenderWorld, channel: u64)->bool
{
    let image = expect rig.frame(world, front(), 64, 64)
    let color = image.pixelColor(32, 32)
    let values: [3] u8 = [color.r, color.g, color.b]
    for value, index in values where index != channel and value >= values[channel]
    {
        return false
    }

    return true
}

// A line shows in front of a surface and not behind it, and takes the material of a variant.
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    let near = lineAndSquare(0.5)
    expect rig.renderer.upload(ref near)
    var world: RenderWorld
    world.extract(ref near)
    Swag.require(centerIs(ref rig, ref world, 2))
    expect rig.renderer.setVariant(ref near, 0)
    Swag.require(centerIs(ref rig, ref world, 1))

    let far = lineAndSquare(-0.5)
    expect rig.renderer.upload(ref far)
    world.extract(ref far)
    Swag.require(centerIs(ref rig, ref world, 0))

    // A line on the surface stays in front of it.
    let flush = lineAndSquare(0)
    expect rig.renderer.upload(ref flush)
    world.extract(ref flush)
    Swag.require(centerIs(ref rig, ref world, 2))
}

// A pixel close to a line picks its instance, and farther ones the surface, in a frame as in the tile
// of one pixel. A hidden line is not picked.
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene = lineAndSquare(0.5)
    expect rig.renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let square = world.instancesOf(0)[0]
    let line   = world.instancesOf(1)[0]
    let target = expect rig.gpu.createTarget({width: 128, height: 128})
    defer rig.gpu.destroyTarget(target)
    let frame = expect rig.renderer.renderPicking(ref world, front(), target, {})
    for offset in [0_u32, 4, 12]
    {
        let expected = offset < 12 ? line : square
        let hit      = frame.hit(64 + offset, 64)
        let pixel    = expect rig.renderer.pickPixel(ref world, front(), 128, 128, 64 + offset, 64)
        Swag.require(hit.instance == expected and pixel.instance == expected)
        Swag.require(Math.abs(hit.position.z - (offset < 12 ? 0.5 : 0)) < 0.05 and Math.abs(pixel.depth - hit.depth) < 1e-4)
    }

    scene.nodes[1].visible = false
    world.refresh(ref scene, [1])
    Swag.require((expect rig.renderer.pickPixel(ref world, front(), 128, 128, 64, 64)).instance == square)
}

// The marks of a view are culled with their instances, and a large set run by run.
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene: Scene
    var mesh:  Mesh
    var cloud = MarkSet{kind: .Points}
    let half  = SceneMarks.RunVertices
    cloud.positions.reserve(half * 2)
    for index in half * 2
    {
        let x = index < half ? -10.0_f32 : 10
        cloud.positions.add({x, cast(f32, index % 1024) / 1024, 0})
    }

    mesh.marks.add(#move cloud)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    expect rig.renderer.upload(ref scene)
    Swag.require(rig.renderer.marks.sets.count == 2)
    var world: RenderWorld
    world.extract(ref scene)

    let left  = OrbitCamera{target: {-10, 0.5, 0}, distance: 3, yaw: Angle.fromDegrees(0), pitch: Angle.fromDegrees(0)}
    let sides = CullPlanes.from(left.viewMatrix().multiplied(left.projectionMatrix(1)))
    var draws: Array!{MarkDraw}
    rig.renderer.marks.cull(ref world, sides, ref draws)
    Swag.require(draws.count == 1 and draws[0].set == 0)
    let storage = draws.storage()

    world.setTransform(world.instancesOf(0)[0], Matrix4x4.createTranslation({-20, 0, 0}))
    rig.renderer.marks.cull(ref world, sides, ref draws)
    Swag.require(draws.count == 1 and draws[0].set == 1 and draws.storage() == storage)
    world.remove(world.instancesOf(0)[0])
    rig.renderer.marks.cull(ref world, sides, ref draws)
    Swag.require(draws.isEmpty())
}
