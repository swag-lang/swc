#global private

using Core, Core.Math

// Returns a renderer of the uploaded `scene` that streams its meshes from the packs it cooks into
// `directory`, cuts the clusters of the camera and of the shadow casters on the GPU when
// `gpuCulling` is set, on the CPU otherwise, with shadows, without the screen-space passes or the
// environment's light, with a linear output, the clusters drawn through the mesh stages when
// `meshShaders` is set, and the sun shadowed through single-sampled virtual shadow maps when
// `virtual` is set.
func shadowClusterRenderer(gpu: IDevice, scene: *const Scene, directory: string, gpuCulling: bool, meshShaders = false, virtual = false)->Renderer
{
    var result = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    result.settings.meshShaders = meshShaders
    if virtual
    {
        result.settings.samples = 1
        result.settings.shadows.virtual.enabled  = true
        result.settings.shadows.virtual.poolSize = 2048
    }

    result.settings.toneMapper           = .Clamp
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
// and draws one by one. The GPU finds a caster of the ground whose classic level is cheaper in
// the widest cascade, so the casters of that view, first seeded from the shadow culling, are
// queued from then on, each with its own decision, as the CPU's; the other views keep seeding.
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
    Swag.require(queuedShadowViews(ref onGpu) > 0, "the GPU finds no caster whose classic level is cheaper: the test shows nothing of the gate")
    Swag.require(seededShadowViews(ref onGpu).views > 0, "the views where the clusters are cheaper no longer seed their casters")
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
                   buckets,
                   casters,
                   cpuCasters(ref onGpu),
                   cpuCasters(ref cpu),
                   shaded,
                   moved)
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

// Returns a world of `scene` with 144 more instances of its first mesh in 12 rows and columns 3
// units apart, none over the first one, lit by a low sun.
func shadowGrid(scene: *Scene)->RenderWorld
{
    var result: RenderWorld
    result.extract(scene)
    for row in 12
    {
        for column in 12
        {
            let x = cast(f32, column) * 3 - 16.5
            let z = cast(f32, row) * 3 - 16.5
            discard result.add(0, Matrix4x4.createTranslation({x, 0, z}))
        }
    }

    discard result.addLight({kind: .Directional, intensity: 2}, Matrix4x4.createLookAt({0, 0, 0}, {0.4, -1, 0.2}, {0, 1, 0}).inverted())
    return result
}

// Returns whether shadow view `index` of the last frame of `renderer` queues the casters of the
// seeded primitives on the CPU.
func queuesShadowView(renderer: *const Renderer, index: u64)->bool
{
    let queued = renderer.viewState.shadowCulling.queuedViews.toSlice()
    return index < queued.count and queued[index]
}

// Returns the shadow views of the last frame of `renderer` that queue the casters of the seeded
// primitives on the CPU.
func queuedShadowViews(renderer: *const Renderer)->u32
{
    var result = 0_u32
    for index in renderer.shadows.viewCount where queuesShadowView(renderer, index)
    {
        result += 1
    }

    return result
}

// Returns the shadow views of the last frame of `renderer` that seed the casters the GPU's cut
// draws, how many of them are pages of a virtual shadow map, and the casters the CPU listed in
// those views.
func seededShadowViews(renderer: *const Renderer)->{views: u32, pages: u32, cpuCasters: u64}
{
    var result: #returntype
    for index in renderer.shadows.viewCount where renderer.shadowClustersOf(index).count and not queuesShadowView(renderer, index)
    {
        result.views      += 1
        result.cpuCasters += renderer.shadows.views[index].keys.count
        if renderer.shadows.views[index].paged
        {
            result.pages += 1
        }
    }

    return result
}

// The casters of a grid of rippled grounds are seeded from the shadow culling (std.prism.098): in
// the shadow views where no classic level is cheaper than the clusters, no view of the cut is
// queued on the CPU and the CPU lists no caster, yet the frame equals the CPU's, which cuts and
// draws each caster one by one.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("seeded cluster shadows: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path   = writeWavesDocument(ref files, 144, 0.06)
    var scene  = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world  = shadowGrid(ref scene)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 40, pitch: Angle.fromDegrees(35)}

    var cpu      = shadowClusterRenderer(gpu, ref scene, directory.toString(), false)
    let expected = drawSettledShadows(gpu, ref cpu, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    Swag.require(cpuCasters(ref cpu) > 0, "the CPU lists no caster: the test shows nothing")

    var onGpu   = shadowClusterRenderer(gpu, ref scene, directory.toString(), true)
    let image   = drawSettledShadows(gpu, ref onGpu, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.shadowBuckets.count > 0)
    let culling = ref onGpu.viewState.gpuCulling
    let views   = seededShadowViews(ref onGpu)
    let casters = shadowClusterDraws(gpu, ref onGpu)
    let queued  = queuedShadowViews(ref onGpu)
    Swag.require(culling.seeded and culling.seeds[0].shadow != ClusterSeedPrimitive.NoBucket, "the shadow culling seeds no caster of the cut")
    Swag.require(views.views > 0 and casters > 0, "the seeded casters draw no cluster")
    Swag.require(views.cpuCasters == 0, "the CPU lists casters in the views that seed them")
    Swag.require(queued != 0 or culling.cut.constants.viewCount == 0, "the CPU queues views of the cut")
    Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the seeded casters shadow other pixels than those the CPU cuts")
    Console.printf("seeded cluster shadows: % shadow views seed their casters, % queue them, % clusters drawn, % views of the cut queued, % CPU casters against % on the CPU, the same pixels as the CPU's cut\n",
                   views.views,
                   queued,
                   casters,
                   culling.cut.constants.viewCount,
                   cpuCasters(ref onGpu),
                   cpuCasters(ref cpu))
}

// Draws every page of the virtual shadow maps of `renderer` again, until a frame draws none, and
// returns that frame with the most shadow views that seeded their casters in a frame and the most
// that queued them.
func drawPagesAgain(gpu: IDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)->{image: Pixel.Image, seeded: u32, queued: u32}
{
    var result: #returntype
    renderer.shadows.virtual.invalidateDrawn()
    for 32
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
        result.seeded = Math.max(result.seeded, seededShadowViews(renderer).pages)
        var queued = 0_u32
        for index in renderer.shadows.viewCount where renderer.shadows.views[index].paged and queuesShadowView(renderer, index)
        {
            queued += 1
        }

        result.queued = Math.max(result.queued, queued)
        let stats = renderer.virtualShadowStats()
        if stats.primed != 0 and stats.drawn == 0
        {
            break
        }
    }

    result.image = expect gpu.readTarget(target)
    return result
}

// The pages of the virtual shadow maps are shadow views like the cascades: the casters of the
// rippled ground are seeded in the pages the frame draws. Once its clusters settle, the renderer
// draws every page again with seeded casters, then with every view queuing its casters on the CPU,
// each with its own decision: the same pages are asked for and resident, and the pixels are the
// same.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount or
       not gpu.features().compute or
       not gpu.features().sampledDepth
    {
        Console.printf("seeded cluster pages: no indirect draws with a count, compute or sampled depth, nothing to compare\n")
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

    // The clusters settle under the cascades, then the pages draw.
    var onGpu = shadowClusterRenderer(gpu, ref scene, directory.toString(), true, virtual: true)
    onGpu.settings.shadows.virtual.enabled = false
    discard drawSettledShadows(gpu, ref onGpu, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.shadowBuckets.count > 0)
    onGpu.settings.shadows.virtual.enabled = true
    discard drawPagesAgain(gpu, ref onGpu, ref world, camera, target)

    let seeded = drawPagesAgain(gpu, ref onGpu, ref world, camera, target)
    let pages  = onGpu.virtualShadowStats()
    Swag.require(pages.primed != 0 and pages.resident > 0, "the frame shadows through no page: the test shows nothing")
    Swag.require(seeded.seeded > 0, "the shadow culling seeds no caster in the pages")

    let culling = ref onGpu.viewState.gpuCulling
    culling.shadowDemoted.resize(1024)
    for ref demoted in culling.shadowDemoted
    {
        deref demoted = true
    }

    let queued = drawPagesAgain(gpu, ref onGpu, ref world, camera, target)
    let stats  = onGpu.virtualShadowStats()
    Swag.require(queued.queued > 0 and queued.seeded == 0, "the pages still seed their casters")
    Swag.require(stats.requested == pages.requested and stats.resident == pages.resident, "the seeded casters change the pages asked for or resident")
    Swag.require(seeded.image.pixels.toSlice() == queued.image.pixels.toSlice(), "the casters seeded in the pages shadow other pixels than those queued on the CPU")
    Console.printf("seeded cluster pages: % pages asked for, % resident, up to % pages seed their casters in a frame and % queue them, the same pixels as the queued casters\n",
                   stats.requested,
                   stats.resident,
                   seeded.seeded,
                   seeded.queued)
}
