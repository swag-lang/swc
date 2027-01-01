#global private

using Core, Core.Math

// A view can retire its GPU cluster cut when its world empties, then rebuild it
// from resident pages without changing the image.
#[Swag.TestTag("integration.renderer.vulkan.clusterempty")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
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
    renderer.settings.toneMapper = .Clamp
    renderer.settings.solarSky.enabled = false
    renderer.settings.shadows.enabled = false
    renderer.settings.screenSpace.enabled = false
    renderer.settings.gpuCulling = true
    renderer.viewState.gpuCulling.cut.cameraGates = false
    expect renderer.upload(ref scene)
    renderer.setMeshLevelError(0)
    renderer.setMeshLevelFade(0)
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    let clear = Vector4{0, 0, 0, 1}
    drawClustersUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool =>
        not renderer.gpuCulling.buckets.isEmpty())
    Swag.require(renderer.gpuCulling.clusters and not renderer.gpuCulling.cut.frames.isEmpty())
    expect renderer.render(ref world, camera, target, clear)
    let before = expect readTarget(gpu, target)

    world.clear()
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(renderer.gpuCulling.buffers.isEmpty())
    Swag.require(renderer.gpuCulling.cut.frames.isEmpty())
    Swag.require(countDifferent(before, expect readTarget(gpu, target)) > 0)
    world.extract(ref scene)
    drawClustersUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool =>
        not renderer.gpuCulling.buckets.isEmpty())
    Swag.require(renderer.gpuCulling.clusters and not renderer.gpuCulling.cut.frames.isEmpty())
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(countDifferent(before, expect readTarget(gpu, target)) == 0)
    Swag.require(device.stats().stateMismatches == 0)
    Swag.require(device.stats().validationMessages == 0)
}
