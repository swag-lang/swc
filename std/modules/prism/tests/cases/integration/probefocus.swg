#global private

using Core, Core.Math

func probeFloor(half: f32)->Scene
{
    var floor: Primitive
    for point in [Vector3{-half, 0, -half}, Vector3{-half, 0, half}, Vector3{half, 0, half}, Vector3{half, 0, -half}]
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
    return scene
}

// A 20 cm model and a 100 square kilometer world share the same probe budget.
// In the large world, moving to the opposite edge must keep the focus local.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    for half in [0.1_f32, 5000_f32]
    {
        let scene = probeFloor(half)
        var world: RenderWorld
        world.extract(ref scene)
        var renderer = expect Renderer.create(gpu, {quality: .High})
        expect renderer.upload(ref scene)
        var camera: OrbitCamera
        camera.pitch       = Angle.fromDegrees(89)
        camera.sceneRadius = scene.bounds().radius()
        camera.distance    = half < 1 ? 0.1 : 30
        for side in [-1_f32, 1_f32]
        {
            camera.target.x = side * half * 0.9
            for _ in 8
            {
                expect renderer.render(ref world, camera, target, {})
            }

            let volume = ref renderer.globalIllumination.volume
            Swag.require(volume.focus.width > 0 and volume.rayBudget == 131072)
            Swag.require(volume.spacing[0] <= (half < 1 ? 0.02 : 1))
            Swag.require(volume.spacing[2] == 4 * volume.baseSpacing)
            let first = cast(f32, volume.origins[0][0]) * volume.spacing[0]
            Swag.require(first < camera.target.x and first + 15 * volume.spacing[0] > camera.target.x)
        }
    }
}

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
        reportSkippedCase()
        return
    }

    let scene = probeFloor(30)
    var world: RenderWorld
    world.extract(ref scene)

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.emissiveLights = false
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
    for _ in 8
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let wide = renderer.globalIllumination.volume.spacing
    Swag.require(wide[0] == 1 and wide[1] == 1 and wide[2] == 8)
    camera.distance = 1
    for _ in 8
    {
        expect renderer.render(ref world, camera, target, {})
    }

    Swag.require(renderer.globalIllumination.volume.spacing[0] == pitch and renderer.globalIllumination.volume.spacing[2] == 4)
    Swag.require(renderer.globalIllumination.volume.frame == 17 and renderer.globalIllumination.irradiance == atlas)
    renderer.settings.globalIllumination.retainScrolledProbes = true
    renderer.settings.globalIllumination.probeSpacing         = 1
    expect renderer.render(ref world, camera, target, {})
    let manual = renderer.globalIllumination.volume.spacing
    Swag.require(manual[0] == 1 and manual[1] == 2 and manual[2] == 4)
    camera.distance = 20
    for _ in 8
    {
        expect renderer.render(ref world, camera, target, {})
    }

    Swag.require(renderer.globalIllumination.volume.spacing == manual)

    // A fixed grid can reserve atlas slots just like the automatic layout.
    // Moving a full active grid away would otherwise overwrite the old probe's slot.
    var sky      = Pixel.Image.create(16, 8, .RGBF32)
    let channels = cast([*] f32, sky.pixels.storage())
    for channel in 16 * 8 * 3
    {
        channels[channel] = 0.5
    }

    expect renderer.setEnvironment(sky, {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16,
                                         irradianceSize: 8, sheenSize: 8, sheenSamples: 8})
    renderer.settings.globalIllumination.probeSpacing = 0.5
    camera.distance = 1
    for _ in 6
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let storageWidth = renderer.globalIllumination.volume.storageCounts[0]
    Swag.require(renderer.globalIllumination.volume.spacing == [0.5_f32, 1, 2, 4])
    Swag.require(storageWidth == 2 * renderer.globalIllumination.volume.counts[0])

    // The slot for the fine probe at world grid coordinate (0, 1, 0) stays
    // intact while it is outside the active grid, then supplies a warm start.
    let data    = renderer.globalIllumination.data
    let offset  = cast(u64, storageWidth) * 48 + 28
    let updates = cast #bit (u32, readFloats(gpu, data, offset, 1)[0])
    Swag.require(updates >= 2)

    // At half a metre over the floor, the sky contributes a positive
    // radiance mean. Scrolling away must preserve the direction as well.
    let momentOffset = cast(u64, renderer.globalIllumination.volume.storageCount()) * 48 + cast(u64, storageWidth) * 32
    let moment       = readFloats(gpu, data, momentOffset, 8)
    Swag.require((cast #bit (u32, moment[1]) >> 16) > 0)
    camera.target.x = 4.5
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.globalIllumination.volume.origins[0][0] > 0)
    Swag.require(renderer.globalIllumination.data == data)
    Swag.require(cast #bit (u32, readFloats(gpu, data, offset, 1)[0]) == updates)
    let retained = readFloats(gpu, data, momentOffset, 8)
    for channel in 8
    {
        Swag.require(cast #bit (u32, retained[channel]) == cast #bit (u32, moment[channel]))
    }

    camera.target.x = 0
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.globalIllumination.volume.origins[0][0] < 0)
    Swag.require(renderer.globalIllumination.volume.spacing == [0.5_f32, 1, 2, 4])
    Swag.require(renderer.globalIllumination.data == data)
    Swag.require(cast #bit (u32, readFloats(gpu, data, offset, 1)[0]) > updates)
}
