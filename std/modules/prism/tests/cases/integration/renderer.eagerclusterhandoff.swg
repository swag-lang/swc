#global private

using Core, Core.Math

// An eager mesh starts with ordinary indexed geometry. The same renderer must
// keep drawing it when the first streamed level retires those vertex buffers.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount or not Renderer.supportsInstanceCulling(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString())
    Swag.require(scene.meshes[0].primitives[0].deferred.isEmpty())

    var world: RenderWorld
    world.extract(ref scene)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 8, brdfTableSamples: 4,
                                               cook: {directory: directory, racyWindow: 0}})
    expect renderer.setEnvironment(Pixel.Image.create(8, 4, .RGBF32), {cubeSize: 16, specularSize: 16, sheenSize: 16})
    renderer.settings.headlight        = 1
    renderer.settings.shadows.enabled  = false
    renderer.settings.solarSky.enabled = false
    renderer.settings.gpuCulling       = true
    renderer.settings.visibilityBuffer = true
    renderer.settings.softwareRaster   = false
    renderer.settings.meshShaders      = false
    renderer.settings.samples          = 1
    renderer.viewState.gpuCulling.cut.cameraGates = false
    renderer.setMeshLevelError(0)
    renderer.setMeshLevelFade(0)

    expect renderer.upload(ref scene)
    Swag.require(renderer.meshStreamingStats().primitives == 1)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.primitives[0].indices.isValid())
    let original = expect Prism.readTarget(gpu, target)
    let before   = original.pixelColor(48, 48)
    Swag.require(before.r or before.g or before.b)

    drawClustersUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool
    {
        return renderer.primitives[0].levelCount > 0 and renderer.viewState.gpuCulling.clusters
    })
    let draw = cameraCutDraws(gpu, ref renderer)
    Swag.require(not renderer.primitives[0].indices.isValid() and draw.clusters > 0 and draw.classic == 0)
    let streamed = expect Prism.readTarget(gpu, target)
    let after    = streamed.pixelColor(48, 48)
    Swag.require(after.r or after.g or after.b)
    Swag.require(device.stats().validationMessages == 0)
}
