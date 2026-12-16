#global private

using Core, Core.Math

// Returns a renderer of the uploaded `scene` that streams its meshes from the packs it cooks into
// `directory`, cuts the clusters of the camera and of the shadow casters on the GPU when
// `gpuCulling` is set, on the CPU otherwise, with shadows, without the screen-space passes or the
// environment's light, with a linear output, and the clusters drawn through the mesh stages
// when `meshShaders` is set.
func shadowClusterRenderer(gpu: IDevice, scene: *const Scene, directory: string, gpuCulling: bool, meshShaders = false)->Renderer
{
    var result = expect Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
    result.settings.meshShaders          = meshShaders
    result.settings.toneMapper           = .Clamp
    result.settings.screenSpace.enabled  = false
    result.settings.solarSky.enabled     = false
    result.settings.shadows.enabled      = true
    result.settings.environmentIntensity = 0
    result.settings.gpuCulling           = gpuCulling
    expect result.upload(scene)
    result.setMeshLevelError(1)
    result.setMeshShadowLevelError(1)
    result.setMeshLevelFade(0)
    return result
}

// Draws `world` through `camera` until `done` holds and a settled run of frames loads and
// releases no cluster, then two more frames, and returns the last frame.
func drawSettledShadows(gpu: IDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, done: func(*Renderer)->bool)->Pixel.Image
{
    for 100
    {
        drawMeshesUntil(renderer, world, camera, target, done)
        let before = renderer.meshStreamingStats()
        drawMeshesUntil(renderer, world, camera, target, done)
        let after = renderer.meshStreamingStats()
        if after.loadedRegions == before.loadedRegions and after.releasedRegions == before.releasedRegions
        {
            break
        }
    }

    for 2
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }

    return expect gpu.readTarget(target)
}

// Returns the draws the last cut of `renderer` appended to the buckets of its shadow views.
func shadowClusterDraws(gpu: IDevice, renderer: *Renderer)->u64
{
    let culling  = ref renderer.viewState.gpuCulling
    let cut      = ref culling.cut
    let output   = cut.output()
    let size     = cut.frames[cut.current].outputCapacity * #sizeof(u32)
    let readback = expect gpu.createBuffer(BufferDesc{size: size, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(output, .AnyRead, .CopySource))
    commands.copyBuffer(output, 0, readback, 0, size)
    commands.barrier(Barrier.ofBuffer(output, .CopySource, .AnyRead))
    let ticket = expect submitList(gpu, ref commands)
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(readback, 0, size)
    let bytes = expect gpu.mapBuffer(readback)
    let words = cast([*] const u32, bytes.buffer)

    var result = 0_u64
    for bucket in culling.shadowBuckets
    {
        result += Math.min(words[bucket.count], bucket.capacity)
    }

    return result
}

// Returns the casters the CPU listed in the shadow views of the last frame of `renderer`.
func cpuCasters(renderer: *const Renderer)->u64
{
    var result = 0_u64
    for view in renderer.shadows.views
    {
        result += view.keys.count
    }

    return result
}

// A rippled ground lit by a low sun casts the shadow of its waves on itself, at the level error of
// its shadow casters, with casters moved away from the light by the error of their clusters. The
// casters' clusters cut on the GPU for the shadow views and drawn by indirect draws from the page
// pool, streamed from what the GPU's cut reads back, give the same pixels as those the CPU cuts
// and draws one by one.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("cluster shadows: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.06)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    discard world.addLight({kind: .Directional, intensity: 2}, Matrix4x4.createLookAt({0, 0, 0}, {0.4, -1, 0.2}, {0, 1, 0}).inverted())
    var camera: OrbitCamera
    camera.distance    = 1.5
    camera.sceneRadius = 2
    camera.orbit(Angle.fromDegrees(20), Angle.fromDegrees(60))

    var cpu      = shadowClusterRenderer(gpu, ref scene, directory.toString(), false)
    let expected = drawSettledShadows(gpu, ref cpu, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    Swag.require(cpu.meshStreamingStats().drawnRegions > 0, "the CPU draws no cluster: the test shows nothing")

    var onGpu   = shadowClusterRenderer(gpu, ref scene, directory.toString(), true)
    let image   = drawSettledShadows(gpu, ref onGpu, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.shadowBuckets.count > 0)
    let culling = ref onGpu.viewState.gpuCulling
    let casters = shadowClusterDraws(gpu, ref onGpu)
    Swag.require(culling.clusters and culling.shadowBuckets.count > 0, "the GPU cuts no shadow caster")
    Swag.require(casters > 0, "the GPU's cut draws no cluster in the shadow views")
    Swag.require(cpuCasters(ref onGpu) < cpuCasters(ref cpu), "the CPU still lists the casters the GPU cuts")
    Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the casters the GPU cuts shadow other pixels than those the CPU cuts")
    let buckets = culling.shadowBuckets.count

    // The casters' distances from the light, which the GPU's cut writes for each cluster, move
    // pixels of the frame.
    onGpu.casterOffsets = false
    for 2
    {
        expect onGpu.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let unmoved = expect gpu.readTarget(target)
    onGpu.casterOffsets = true
    var moved = 0_u32
    for y in 96
    {
        for x in 96
        {
            if image.pixelColor(x, y).argb != unmoved.pixelColor(x, y).argb
            {
                moved += 1
            }
        }
    }

    Swag.require(moved > 0, "the casters' distances from the light change no pixel: the test shows nothing of them")

    // The shadows show in the frame.
    var unshadowed = shadowClusterRenderer(gpu, ref scene, directory.toString(), true)
    unshadowed.settings.shadows.enabled = false
    let unlit  = drawSettledShadows(gpu, ref unshadowed, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
    var shaded = 0_u32
    for y in 96
    {
        for x in 96
        {
            if image.pixelColor(x, y).argb != unlit.pixelColor(x, y).argb
            {
                shaded += 1
            }
        }
    }

    Swag.require(shaded > 0, "the shadows change no pixel: the test shows nothing")
    Console.printf("cluster shadows: % shadow buckets, % clusters drawn by the GPU's cut in the shadow views, % CPU casters against % on the CPU, % pixels shadowed, % moved by the casters' distances, the same pixels as the CPU's cut\n",
                   buckets, casters, cpuCasters(ref onGpu), cpuCasters(ref cpu), shaded, moved)
}

// The casters' clusters the GPU cuts for the shadow views, drawn through the task and mesh stages
// from the cut's mesh task arguments, moved away from the light by the distance the cut wrote for
// each, give the same pixels as their indexed indirect draws.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount or not gpu.features().meshShaders
    {
        Console.printf("cluster shadows through the mesh stages: no mesh shaders or indirect counts, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.06)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    discard world.addLight({kind: .Directional, intensity: 2}, Matrix4x4.createLookAt({0, 0, 0}, {0.4, -1, 0.2}, {0, 1, 0}).inverted())
    var camera: OrbitCamera
    camera.distance    = 1.5
    camera.sceneRadius = 2
    camera.orbit(Angle.fromDegrees(20), Angle.fromDegrees(60))

    let cuts     = func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.shadowBuckets.count > 0
    var indexed  = shadowClusterRenderer(gpu, ref scene, directory.toString(), true)
    let expected = drawSettledShadows(gpu, ref indexed, ref world, camera, target, cuts)
    var meshed   = shadowClusterRenderer(gpu, ref scene, directory.toString(), true, true)
    let image    = drawSettledShadows(gpu, ref meshed, ref world, camera, target, cuts)

    let culling = ref meshed.viewState.gpuCulling
    Swag.require(culling.shadowBuckets.count > 0, "the GPU cuts no shadow caster")
    for bucket in culling.shadowBuckets
    {
        Swag.require(bucket.meshPipeline != PipelineCache.Missing, "a bucket of the casters does not take the mesh stages")
    }

    for bucket in indexed.viewState.gpuCulling.shadowBuckets
    {
        Swag.require(bucket.meshPipeline == PipelineCache.Missing, "a bucket of the casters takes the mesh stages without mesh shaders")
    }

    let buckets = culling.shadowBuckets.count
    let casters = shadowClusterDraws(gpu, ref meshed)
    Swag.require(casters > 0, "the GPU's cut draws no cluster in the shadow views")
    Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the casters drawn through the mesh stages shadow other pixels than their indexed draws")

    // The casters' distances from the light move pixels through the mesh stages too.
    meshed.casterOffsets = false
    for 2
    {
        expect meshed.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let unmoved = expect gpu.readTarget(target)
    var moved   = 0_u32
    for y in 96
    {
        for x in 96
        {
            if image.pixelColor(x, y).argb != unmoved.pixelColor(x, y).argb
            {
                moved += 1
            }
        }
    }

    Swag.require(moved > 0, "the casters' distances from the light change no pixel through the mesh stages")
    Console.printf("cluster shadows through the mesh stages: % shadow buckets, % clusters, the same pixels as the indexed draws, % moved by the casters' distances\n", buckets, casters, moved)
}
