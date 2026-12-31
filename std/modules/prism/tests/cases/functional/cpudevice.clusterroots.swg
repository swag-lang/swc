#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Far instances whose coarsest classic level is within the error still load the root of their
// hierarchy when a view sees part of it: the edge of the screen cuts some of them. Both cuts, on the
// CPU and on the GPU, come to draw clusters.
#test
{
    let device = expect openCpuTestDevice(meshShaders: false)
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    for row in 12
    {
        for column in 12
        {
            let x = cast(f32, column) * 3 - 16.5
            let z = cast(f32, row) * 3 - 16.5
            discard world.add(0, Matrix4x4.createTranslation({x, 0, z}))
        }
    }

    let camera = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 40, pitch: Angle.fromDegrees(35)}
    for onGpu in [false, true]
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 64, brdfTableSamples: 128, cook: {directory: directory, racyWindow: 0}})
        renderer.settings = cpuRenderSettings()
        renderer.settings.shadows.enabled = false
        renderer.settings.gpuCulling      = onGpu
        expect renderer.upload(ref scene)
        renderer.setMeshLevelError(1)
        renderer.setMeshLevelFade(0)
        drawClustersUntil(ref renderer, ref world, camera, target, func(it: *Renderer)->bool => it.settings.gpuCulling ? it.viewState.gpuCulling.buckets.count > 0 : it.meshStreamingStats().drawnRegions > 0)
    }
}

// Instances wholly in view, whose coarsest classic level is within the error, load the root of
// their hierarchy too when the frame cuts on the GPU, though it saves no triangle: it takes them,
// and their casters, off the CPU. Until the first level arrives, no processor lists the casters,
// which have nothing to draw; then they cast.
#test
{
    let device = expect openCpuTestDevice(meshShaders: false)
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    for column in 8
    {
        discard world.add(0, Matrix4x4.createTranslation({cast(f32, column) * 3 - 10.5, 0, 0}))
    }

    let sun = Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0.5}, {0, 1, 0}).inverted()
    discard world.addLight(Light{kind: .Directional, intensity: 3}, sun)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 64, brdfTableSamples: 128, cook: {directory: directory, racyWindow: 0}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.gpuCulling       = true
    renderer.settings.gpuShadowCulling = true
    expect renderer.upload(ref scene)
    renderer.setMeshLevelError(1000)
    renderer.setMeshLevelFade(0)

    let camera = OrbitCamera{target: {0, 0, 0}, distance: 60, sceneRadius: 40, pitch: Angle.fromDegrees(35)}
    expect renderer.render(ref world, camera, target, {})
    let culling = ref renderer.viewState.shadowCulling
    Swag.require(culling.active and culling.empty.count and culling.empty[0], "a mesh without geometry is not left out")
    Swag.require(culling.ordered.isEmpty(), "the CPU walks casters that have nothing to draw")

    drawClustersUntil(ref renderer, ref world, camera, target, func(it: *Renderer)->bool
    {
        let streaming = it.meshStreaming
        if not streaming or not streaming.hasClusters
        {
            return false
        }

        let dag = ref streaming.meshes[0].clusters
        return not dag.isEmpty() and dag.isGroupResident(dag.root())
    })
    Swag.require(not culling.empty[0], "a mesh with levels still counts as empty")
}
