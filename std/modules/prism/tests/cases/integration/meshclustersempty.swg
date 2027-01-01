#global private

using Core, Core.Math

// A mesh-shader view retires its per-frame tables when its world empties, while
// the accumulated task-stage counts survive and the reloaded image stays the same.
#[Swag.TestTag("integration.renderer.vulkan.meshclustersempty")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().meshShaders or not gpu.features().maxMeshTaskGroups
    {
        reportSkippedCase()
        return
    }

    var files = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = writeWavesDocument(ref files, 144, 0)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory.toString(), racyWindow: 0}})
    with renderer.settings
    {
        .samples = 1
        .toneMapper = .Clamp
        .solarSky.enabled = false
        .shadows.enabled = false
        .screenSpace.enabled = false
        .gpuCulling = false
        .meshShaders = true
    }
    expect renderer.upload(ref scene)
    renderer.setMeshLevelError(0)
    renderer.setMeshLevelFade(0)
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    let clear = Vector4{0, 0, 0, 1}
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshRuns > 0)
    expect renderer.render(ref world, camera, target, clear)
    let before = expect readTarget(gpu, target)
    let counters = renderer.meshClusters.counters
    Swag.require(counters.isValid() and not renderer.meshClusters.buffers.isEmpty())
    renderer.finishFrames()
    let counted = readFloats(gpu, counters, 0, 4)
    let launched = cast #bit (u32, counted[0])
    Swag.require(launched > 0)

    // Submit more frames before the empty world retires their records and page descriptors.
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, clear)
    }
    world.clear()
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(renderer.meshClusters.buffers.capacity == 0 and renderer.meshClusters.counters == counters)
    let empty = expect readTarget(gpu, target)
    Swag.require(countDifferent(before, empty) > 0)
    renderer.finishFrames()
    let retained = readFloats(gpu, counters, 0, 4)
    Swag.require(cast #bit (u32, retained[0]) >= launched)

    world.extract(ref scene)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshRuns > 0)
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(not renderer.meshClusters.buffers.isEmpty() and renderer.meshClusters.counters == counters)
    Swag.require(countDifferent(before, expect readTarget(gpu, target)) == 0)
    Swag.require(device.stats().stateMismatches == 0)
    Swag.require(device.stats().validationMessages == 0)
}
