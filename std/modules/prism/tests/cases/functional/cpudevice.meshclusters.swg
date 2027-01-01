#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Draws the mesh clusters of the renderer through its task and mesh shaders on the CPU device, and
// compares them with the indexed draws of the same clusters: the vertex path.

// How a comparison draws the waves.
struct ClusterPath
{
    name:        string
    cells:       u32      // Squares along a side of the waves.
    samples:     u32      // Samples of a pixel.
    gpuCut:      bool     // The clusters are cut by a compute shader, and drawn by indirect draws.
    visibility:  bool     // The frame goes through the visibility buffer.
    shadows:     bool     // A low sun casts the shadows of the waves on themselves, from clusters too.
    screenSpace: bool     // The frame goes through the G-buffer, whose normals are compared too.
    levelError:  f32      // Largest error of the levels, in pixels; zero draws full detail.
}

// Returns a renderer of the deferred waves of `scene` that cooks into `directory` and draws them
// through `path`, with the task and mesh stages when `meshShaders` is set.
func clusterRenderer(gpu: IDevice, scene: *const Scene, directory: string, path: ClusterPath, meshShaders: bool)->Renderer
{
    var result = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 64, brdfTableSamples: 128, cook: {directory: directory, racyWindow: 0}})
    result.settings = cpuRenderSettings()
    with result.settings
    {
        .samples                          = path.samples
        .shadows.enabled                  = path.shadows
        .visibilityBuffer                 = path.visibility
        .gpuCulling                       = path.gpuCut
        .meshShaders                      = meshShaders
        .screenSpace.enabled              = path.screenSpace
        .screenSpace.occlusion.enabled    = false
        .screenSpace.reflections.enabled  = false
        .screenSpace.diffuse.enabled      = false
        .screenSpace.antiAliasing.enabled = false
        .screenSpace.temporal.jitter      = false
    }

    if path.shadows
    {
        // The sun alone, in small shadow maps.
        result.settings.environmentIntensity = 0
        result.settings.shadows.atlasSize    = 1024
        result.settings.shadows.cascadeCount = 2
        result.settings.shadows.cascadeSize  = 512
        result.settings.shadows.softShadows  = false
    }

    expect result.upload(scene)
    result.setMeshLevelError(path.levelError)
    result.setMeshShadowLevelError(path.levelError)
    result.setMeshLevelFade(0)
    return result
}

// Reports whether the last frame of `renderer` drew clusters of the streamed waves.
func drawsClusters(renderer: *Renderer)->bool
{
    if renderer.settings.gpuCulling
    {
        return renderer.viewState.gpuCulling.buckets.count > 0
    }

    return renderer.meshStreamingStats().drawnRegions > 0
}

// Returns the settled frames of `renderer` seen by `camera`: the lit one, and the normals in the
// screen-space path. `draws` receives the draws of the lit one.
func clusterFrames(device: *CpuDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, path: ClusterPath, draws: *u64)->Array!{Pixel.Image}
{
    let gpu:    IDevice = device
    var result: #returntype
    drawMeshesUntil(renderer, world, camera, target, ref drawsClusters)

    // The cut asks for clusters one frame, and draws them another one: wait for a run without a load.
    for _ in 100
    {
        let before = renderer.meshStreamingStats()
        drawMeshesUntil(renderer, world, camera, target, ref drawsClusters)
        let after = renderer.meshStreamingStats()
        if after.loadedRegions == before.loadedRegions and after.releasedRegions == before.releasedRegions
        {
            break
        }
    }

    let before = device.stats().draws
    expect renderer.render(world, camera, target, {0, 0, 0, 1})
    deref draws = device.stats().draws - before
    result.add(expect Prism.readTarget(gpu, target))
    if path.screenSpace
    {
        renderer.settings.screenSpace.debugView = .Normals
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
        result.add(expect Prism.readTarget(gpu, target))
    }

    return result
}

// Requires that the mesh stages of `renderer` drew casters of the shadow views, and that the shadows show in
// `lit`, its last frame.
func requireShadows(gpu: IDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, lit: *const Pixel.Image)
{
    var buckets = 0_u64
    for bucket in renderer.viewState.gpuCulling.shadowBuckets where bucket.level == NoLevel
    {
        Swag.require(bucket.meshPipeline != PipelineCache.Missing, "a bucket of the casters does not take the mesh stages")
        buckets += 1
    }

    Swag.require(buckets > 0, "the GPU cuts no cluster of a caster")
    renderer.settings.shadows.enabled = false
    expect renderer.render(world, camera, target, {0, 0, 0, 1})
    let unshadowed = expect Prism.readTarget(gpu, target)
    var shadowed   = 0_u32
    for y in cast(s32, lit.height)
    {
        for x in cast(s32, lit.width)
        {
            shadowed += unshadowed.pixelColor(x, y).argb != lit.pixelColor(x, y).argb ? 1 : 0
        }
    }

    Console.println(Format.toString("cpu mesh clusters: % buckets of casters, % pixels shadowed", buckets, shadowed))
    Swag.require(shadowed > lit.width * lit.height / 16, "the shadows hardly show: the test shows nothing")
}

// Requires that the task and mesh stages draw through `path` the pixels of the indexed draws, on a
// view of `size` pixels that `camera` sees.
func compareClusters(path: ClusterPath, size: u32, camera: OrbitCamera)
{
    let device = expect openCpuTestDevice(meshShaders: true)
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: size, height: size})
    var files        = documentFiles()
    let directory    = cookDirectory()
    defer catch Directory.delete(directory, true)
    let document = writeWavesDocument(ref files, path.cells, path.shadows ? 0.06 : 0.025)
    let scene    = expect Scene.load(document.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    if path.shadows
    {
        discard world.addLight({kind: .Directional, intensity: 2}, Matrix4x4.createLookAt({0, 0, 0}, {1, -0.25, 0.3}, {0, 1, 0}).inverted())
    }

    var timer: Time.Stopwatch
    timer.start()
    var indexedDraws, meshDraws: u64
    var indexed  = clusterRenderer(gpu, ref scene, directory.toString(), path, false)
    let expected = clusterFrames(device, ref indexed, ref world, camera, target, path, ref indexedDraws)
    let middle   = timer.elapsedMilliseconds()
    var meshed   = clusterRenderer(gpu, ref scene, directory.toString(), path, true)
    let drawn    = clusterFrames(device, ref meshed, ref world, camera, target, path, ref meshDraws)
    Swag.require(meshed.meshPipelines.count() > 0, "no cluster took the mesh stages")
    Swag.require(indexed.meshPipelines.count() == 0)
    if path.gpuCut
    {
        var buckets = 0_u64
        for bucket in meshed.viewState.gpuCulling.buckets where bucket.meshDepth != PipelineCache.Missing and bucket.meshShading != PipelineCache.Missing
        {
            buckets += 1
        }

        Swag.require(meshed.viewState.gpuCulling.clusters and buckets > 0, "no bucket of the cut takes the mesh stages")
    }

    for renderer in [ref indexed, ref meshed]
    {
        discard requireVisibilityPath(renderer, path.screenSpace, path.visibility)
    }

    if path.shadows
    {
        requireShadows(gpu, ref meshed, ref world, camera, target, ref drawn[0])
    }

    var covered = 0_u32
    for y in size
    {
        for x in size
        {
            let p = expected[0].pixelColor(cast(s32, x), cast(s32, y))
            covered += (p.r or p.g or p.b) ? 1 : 0
        }
    }

    Console.println(Format.toString("cpu mesh clusters, %: % pixels covered, % draws indexed in % ms, % through the mesh stages in % ms",
                                    path.name,
                                    covered,
                                    indexedDraws,
                                    middle,
                                    meshDraws,
                                    timer.elapsedMilliseconds() - middle))
    Swag.require(covered > size * size / 4, "the waves do not cover the view: the test shows nothing")
    Swag.require(drawn.count == expected.count)
    for i in drawn.count
    {
        Swag.require(drawn[i].pixels.toSlice() == expected[i].pixels.toSlice(), "the mesh stages draw other pixels than the indexed draws")
    }
}

const WavesCamera = OrbitCamera{target: {0, 0, 0}, distance: 0.68, sceneRadius: 2, pitch: Angle.fromDegrees(75)}

// The clusters that the CPU cuts.
#test
{
    compareClusters({name: "forward", cells: 96, samples: 1}, 48, WavesCamera)
}

// The clusters that a compute shader cuts, at full detail and then with mixed levels.
#test
{
    compareClusters({name: "gpu cut", cells: 64, samples: 1, gpuCut: true}, 48, WavesCamera)
}

#test
{
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(40)}
    compareClusters({name: "gpu cut, mixed levels", cells: 64, samples: 1, gpuCut: true, levelError: 1}, 48, camera)
}

// The clusters drawn into the G-buffer.
#test
{
    compareClusters({name: "g-buffer", cells: 64, samples: 1, screenSpace: true}, 48, WavesCamera)
}

// The clusters drawn into the visibility buffer, which names the triangle of each pixel by the number that the mesh
// shader gives it.
#test
{
    compareClusters({name: "visibility", cells: 64, samples: 1, visibility: true}, 48, WavesCamera)
}

// The visibility buffer in the G-buffer pass.
#test
{
    compareClusters({name: "gpu cut, visibility in the g-buffer", cells: 64, samples: 1, gpuCut: true, visibility: true, screenSpace: true}, 48, WavesCamera)
}

// The clusters of the casters, drawn into the shadow maps.
#test
{
    var camera: OrbitCamera
    camera.distance    = 1.5
    camera.sceneRadius = 2
    camera.orbit(Angle.fromDegrees(20), Angle.fromDegrees(60))
    compareClusters({name: "shadows", cells: 48, samples: 1, gpuCut: true, shadows: true, levelError: 1}, 48, camera)
}

// Mesh-shader records are dropped with the world, but their counters and pixels survive reload.
#[Swag.TestTag("functional.renderer.meshclustersempty")]
#test
{
    let device = expect openCpuTestDevice(meshShaders: true)
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let target = expect gpu.createTarget({width: 48, height: 48})
    defer gpu.destroyTarget(target)
    var files = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let document = writeWavesDocument(ref files, 64, 0.025)
    let scene = expect Scene.load(document.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    let path = ClusterPath{name: "empty and reload", cells: 64, samples: 1}
    var renderer = clusterRenderer(gpu, ref scene, directory.toString(), path, true)
    let camera = WavesCamera
    let clear = Vector4{0, 0, 0, 1}
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshRuns > 0)
    expect renderer.render(ref world, camera, target, clear)
    let before = expect Prism.readTarget(gpu, target)
    let counters = renderer.meshClusters.counters
    Swag.require(counters.isValid() and not renderer.meshClusters.buffers.isEmpty())
    renderer.finishFrames()
    let counted = readFloats(gpu, counters, 0, 4)
    let launched = cast #bit (u32, counted[0])
    Swag.require(launched > 0)

    world.clear()
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(renderer.meshClusters.buffers.capacity == 0 and renderer.meshClusters.counters == counters)
    let empty = expect Prism.readTarget(gpu, target)
    Swag.require(countDifferent(before, empty) > 0)
    renderer.finishFrames()
    let retained = readFloats(gpu, counters, 0, 4)
    Swag.require(cast #bit (u32, retained[0]) == launched)

    world.extract(ref scene)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshRuns > 0)
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(not renderer.meshClusters.buffers.isEmpty() and renderer.meshClusters.counters == counters)
    Swag.require(countDifferent(before, expect Prism.readTarget(gpu, target)) == 0)
}
