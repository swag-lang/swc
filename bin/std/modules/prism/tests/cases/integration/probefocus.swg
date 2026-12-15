#global private

using Core, Core.Math

// A close-up and a wide shot of the same floor share their GPU resources.
// The wide view needs the outer grid to span the 20 m drop to the floor.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu)
    {
        return
    }

    var floor: Primitive
    for point in [Vector3{-30, 0, -30}, Vector3{-30, 0, 30}, Vector3{30, 0, 30}, Vector3{30, 0, -30}]
    {
        floor.positions.add(point)
        floor.normals.add(Vector3{0, 1, 0})
    }

    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    floor.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move floor)
    var scene: Scene
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var world: RenderWorld
    world.extract(ref scene)

    var renderer = expect Renderer.create(gpu)
    renderer.settings.emissiveLights = false
    renderer.settings.screenSpace.enabled = false
    renderer.settings.tracedReflections.enabled = false
    with ref renderer.settings.globalIllumination
    {
        .enabled      = true
        .probeCounts  = [8, 8, 8]
        .raysPerProbe = 64
    }

    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)

    var camera: OrbitCamera
    camera.pitch       = Angle.fromDegrees(89)
    camera.sceneRadius = 45
    camera.distance    = 1
    expect renderer.render(ref world, camera, target, {})
    let pitch = renderer.globalIllumination.volume.spacing[0]
    let atlas = renderer.globalIllumination.irradiance
    Swag.require(pitch < 1 and renderer.globalIllumination.volume.spacing[2] == 4)
    camera.distance = 20
    for 8
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let wide = renderer.globalIllumination.volume.spacing
    Swag.require(wide[0] == 1 and wide[1] == 1 and wide[2] == 8)
    camera.distance = 1
    for 8
    {
        expect renderer.render(ref world, camera, target, {})
    }

    Swag.require(renderer.globalIllumination.volume.spacing[0] == pitch and renderer.globalIllumination.volume.spacing[2] == 4)
    Swag.require(renderer.globalIllumination.volume.frame == 17 and renderer.globalIllumination.irradiance == atlas)
    renderer.settings.globalIllumination.probeSpacing = 1
    expect renderer.render(ref world, camera, target, {})
    let manual = renderer.globalIllumination.volume.spacing
    Swag.require(manual[0] == 1 and manual[1] == 2 and manual[2] == 4)
    camera.distance = 20
    for 8
    {
        expect renderer.render(ref world, camera, target, {})
    }

    Swag.require(renderer.globalIllumination.volume.spacing == manual)
}
