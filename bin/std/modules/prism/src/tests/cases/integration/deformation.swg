#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// The offset every variant of the test cube ends up at.
const CubeOffset = Vector3{1.5, 0.5, 0}

// Builds a unit cube with one red material, placed by node 0 at the origin.
func offsetCube()->Prism.Scene
{
    var result:    #returntype
    var primitive: Prism.Primitive
    for corner in 8
    {
        primitive.positions.add({(corner & 1) ? 0.5 : -0.5, (corner & 2) ? 0.5 : -0.5, (corner & 4) ? 0.5 : -0.5})
    }

    let faces: [36] u32 = [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4,
                           2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5]
    primitive.indices.add(faces)
    primitive.material = 0

    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(Prism.Material{baseColor: {0.8, 0.05, 0.05, 1}, metallic: 0, roughness: 0.5})
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    return result
}

// Renders `scene` from a fixed camera looking at the offset cube.
func renderFixed(gpu: Prism.IDevice, scene: *const Prism.Scene)->Pixel.Image fail
{
    var renderer = try Prism.Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    try renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    camera.target      = CubeOffset
    camera.distance    = 5
    camera.sceneRadius = 2
    camera.orbit(Angle.fromDegrees(25), Angle.fromDegrees(-15))

    let target = try gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    return try gpu.readTarget(target)
}

// Returns the largest channel difference between two images of the same size, and the number
// of pixels that are not black in `a`.
func compare(a, b: Pixel.Image)->{difference: s32, covered: u32}
{
    var result: #returntype
    for y in a.height
    {
        for x in a.width
        {
            let first  = a.pixelColor(x, y)
            let second = b.pixelColor(x, y)
            result.difference = Math.max(result.difference, Math.abs(cast(s32, first.r) - second.r))
            result.difference = Math.max(result.difference, Math.abs(cast(s32, first.g) - second.g))
            result.difference = Math.max(result.difference, Math.abs(cast(s32, first.b) - second.b))
            if first.r > 20
            {
                result.covered += 1
            }
        }
    }

    return result
}

// A cube moved by its only joint, and one moved by its only morph target, render like the same
// cube moved by its node: the deformed pipeline matches the plain one.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var moved = offsetCube()
    moved.nodes[0].translation = CubeOffset
    let reference = expect renderFixed(gpu, ref moved)

    // Skinned: every vertex follows joint node 1, which carries the offset.
    var skinned = offsetCube()
    var influences: Prism.SkinInfluences
    for skinned.meshes[0].primitives[0].positions.count
    {
        let joints: [4] u16 = [0, 0, 0, 0]
        influences.joints.add(joints)
        influences.weights.add({1, 0, 0, 0})
    }

    skinned.meshes[0].primitives[0].influences.add(#move influences)
    skinned.nodes.add(Prism.Node{translation: CubeOffset})
    skinned.roots.add(1)
    skinned.nodes[0].skin = 0
    var skin: Prism.Skin
    skin.joints.add(1)
    skin.inverseBindMatrices.add(Matrix4x4.createIdentity())
    skinned.skins.add(#move skin)

    // The node placing a skinned mesh does not move it.
    skinned.nodes[0].translation = {-3, 0, 0}
    let bySkin = expect renderFixed(gpu, ref skinned)

    // Morphed: one target offsets every vertex, at full weight by default.
    var morphed = offsetCube()
    var target: Prism.MorphTarget
    for morphed.meshes[0].primitives[0].positions.count
    {
        target.positions.add(CubeOffset)
    }

    morphed.meshes[0].primitives[0].targets.add(#move target)
    morphed.meshes[0].weights.add(1)
    let byMorph = expect renderFixed(gpu, ref morphed)

    let skinResult = compare(reference, bySkin)
    Swag.require(skinResult.covered > 200)
    Swag.require(skinResult.difference <= 2)

    let morphResult = compare(reference, byMorph)
    Swag.require(morphResult.difference <= 2)

    // At zero weight the morphed cube stays at the origin, so the images differ.
    morphed.meshes[0].weights[0] = 0
    let atRest = expect renderFixed(gpu, ref morphed)
    Swag.require(compare(reference, atRest).difference > 40)
}

// An animated character renders differently at two times of its clip, and every frame of it
// keeps pixels covered: culling never drops it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    let scene    = expect Prism.Scene.load(testFixturePath("khronos/fox.glb"))
    let rig      = Prism.AnimationRig.create(ref scene)
    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var instance = Prism.AnimationInstance.create(ref rig)
    instance.bind(ref world)
    instance.players.add(Prism.AnimationPlayer{clip: 2})

    var camera: Prism.OrbitCamera
    camera.yaw   = Angle.fromDegrees(90)
    camera.pitch = Angle.fromDegrees(10)
    camera.fit(scene.bounds())

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var images: [2] Pixel.Image
    for frame in 2
    {
        instance.players[0].time = cast(f32, frame) * 0.4
        instance.evaluate(ref world)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        images[frame] = expect gpu.readTarget(target)
    }

    let result = compare(images[0], images[1])
    Swag.require(result.covered > 100)
    Swag.require(result.difference > 40)
}
