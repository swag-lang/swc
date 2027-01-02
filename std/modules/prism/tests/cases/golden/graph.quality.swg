#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// The graph of a lit scene for each quality level: what the presets turn on, at the sample count,
// shadow budget and screen-space resolution each one sets, with every effect of the preset running
// on a device that can trace rays, read the triangle of a fragment and add 64-bit values
// atomically, so that `High` and `UltraHigh` draw through the visibility buffer and rasterize
// their small triangles in software. A barrier is counted per pass but not listed, to keep each
// golden a readable length; the effect goldens list them.

func qualityGolden(name: string, quality: RenderQuality)
{
    var scene    = gridScene(3, 3)
    var settings = RenderSettings{}
    settings.setQuality(quality)
    settings.resolution.maxPixels = 0
    discard expect graphGolden(name, ref scene, settings, {size: 96, frames: 3, dump: {barriers: false}, primitiveIds: true, int64: true, indirectFirstInstance: true})
}

#[Swag.TestTag("golden")]
#test
{
    qualityGolden("graph/quality.low", .Low)
}

#[Swag.TestTag("golden")]
#test
{
    qualityGolden("graph/quality.medium", .Medium)
}

#[Swag.TestTag("golden")]
#test
{
    qualityGolden("graph/quality.high", .High)
}

#[Swag.TestTag("golden")]
#test
{
    qualityGolden("graph/quality.ultrahigh", .UltraHigh)
}

// The graph of `High` with `meshShaders` over a dense surface whose clusters stream, on a device
// that runs them: the clusters of the cut are drawn by mesh task draws in the passes of the camera instead
// of indexed draws. The cut is the CPU's: the recording device runs no compute shader, so a GPU
// cut would never ask for a cluster. The resources and barriers are left out: the sizes of the
// cluster pages follow the program configuration, the passes and their draws do not.
#[Swag.TestTag("golden")]
#test
{
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 28, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    device.featureSet.primitiveIds                = true
    device.featureSet.fragmentInt64Atomics        = true
    device.featureSet.meshShaders                 = true
    device.featureSet.maxMeshOutputVertices       = 64
    device.featureSet.maxMeshOutputPrimitives     = 124
    device.featureSet.maxMeshWorkGroupInvocations = 32
    device.featureSet.maxTaskWorkGroupInvocations = 32
    device.featureSet.maxTaskPayloadBytes         = 16384
    device.featureSet.maxMeshTaskGroups           = 65535
    let gpu: IDevice = ref device
    var renderer     = expect Renderer.create(gpu, {quality: .High, cook: {directory: directory, racyWindow: 0}})
    renderer.settings.resolution.maxPixels = 0
    renderer.settings.gpuCulling  = false
    renderer.settings.meshShaders = true
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    renderer.setMeshLevelError(0)
    renderer.setMeshLevelFade(0)

    let camera = OrbitCamera{target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.meshPipelines.count() > 0, "no cluster took the mesh stages")

    let text = dumpFrame("graph/quality.high.meshshaders", ref renderer, ref device, {resources: false, barriers: false})
    assertGraph(text.toString(), "graph/quality.high.meshshaders")
}
