#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A picking frame sees the nearest resident surface, follows its current transform, and places
// hits in output coordinates even when the display scene renders smaller.
#[Swag.TestTag("integration.renderer.vulkan.picking")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.mode                = .Neutral
    renderer.settings.resolution.maxScale = 0.5
    renderer.settings.shadows.enabled     = false

    var scene:     Scene
    var primitive: Primitive
    primitive.positions.add([Vector3{-1, -1, 0}, Vector3{1, -1, 0}, Vector3{-1, 1, 0}])
    primitive.indices.add([0_u32, 1, 2])
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    var cutout = mesh
    cutout.primitives[0].material = 0
    scene.materials.add(Material{alphaMode: .Mask, baseColor: {1, 1, 1, 0}})
    scene.meshes.add(#move mesh)
    scene.meshes.add(#move cutout)
    scene.nodes.add(Node{mesh: 0})
    scene.nodes.add(Node{mesh: 0, translation: {0, 0, 1}})
    scene.nodes.add(Node{mesh: 1, translation: {0, 0, 2}})
    scene.roots.add([0_u32, 1, 2])
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let front = world.instanceOf(1)
    let back  = world.instanceOf(0)

    let camera = OrbitCamera{distance: 4, sceneRadius: 2}
    let target = expect gpu.createTarget({width: 80, height: 64})
    defer gpu.destroyTarget(target)
    let pixel = expect renderer.pickPixel(ref world, camera, 80, 64, 32, 40)
    let first  = expect renderer.renderPicking(ref world, camera, target, {})
    let sample = first.hit(32, 40)
    Swag.require(sample.instance == front and Math.abs(sample.position.z - 1) < 1e-4)
    Swag.require(sample.position.y < 0 and sample.depth > 0 and sample.depth < 1)
    Swag.require(not first.hit(79, 0).isValid() and not first.hit(80, 0).isValid())
    Swag.require(pixel.instance == sample.instance and (pixel.position - sample.position).length() < 1e-4)

    world.setTransform(front, Matrix4x4.createTranslation({4, 0, 1}))
    let second   = expect renderer.renderPicking(ref world, camera, target, {})
    let revealed = second.hit(32, 40)
    Swag.require(revealed.instance == back and Math.abs(revealed.position.z) < 1e-4)
    Swag.require(revealed.depth > sample.depth)
    Swag.require((first.hit(32, 40)).instance == front)
    let revealedPixel = expect renderer.pickPixel(ref world, camera, 80, 64, 32, 40)
    Swag.require(revealedPixel.instance == back and (revealedPixel.position - revealed.position).length() < 1e-4)
}
