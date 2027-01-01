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
    drawClustersUntil(renderer, world, camera, target, done)
    for _ in 2
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }

    return expect Prism.readTarget(gpu, target)
}

// Returns the draws the last cut of `renderer` appended to the buckets of its shadow views: the
// clusters, then the casters drawn at their classic level.
func shadowCutDraws(gpu: IDevice, renderer: *Renderer)->struct {clusters, classic, offsets, unstepped, classicAfterEmpty: u64}
{
    let culling  = ref renderer.viewState.gpuCulling
    let cut      = ref culling.cut
    let output   = cut.output()
    let size     = cut.buffer.capacity * #sizeof(u32)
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

    var result: #returntype
    var view = Swag.U32.Max
    var emptyCluster = false
    for bucket in culling.shadowBuckets
    {
        let drawn = Math.min(words[bucket.count], bucket.capacity)
        if view != bucket.view
        {
            view = bucket.view
            emptyCluster = false
        }
        if bucket.level == NoLevel
        {
            result.clusters += drawn
            emptyCluster = emptyCluster or drawn == 0
        }
        else
        {
            result.classic += drawn
            result.classicAfterEmpty += emptyCluster ? drawn : 0
        }

        for index in drawn
        {
            let offset = cast #bit (f32, words[bucket.position + bucket.capacity + index])
            result.offsets += cast(u64, offset > 0)
            result.unstepped += cast(u64, offset != casterOffsetStep(offset))
        }
    }

    return result
}

// Returns the clusters the last cut of `renderer` appended to the buckets of its shadow views.
func shadowClusterDraws(gpu: IDevice, renderer: *Renderer)->u64 => shadowCutDraws(gpu, renderer).clusters

// Returns the casters the CPU listed in the shadow views of the last frame of `renderer`.
func cpuCasters(renderer: *const Renderer)->u64
{
    let submitted = ref renderer.frameSlots[renderer.frameSlot]
    var result    = 0_u64
    for index in renderer.shadows.viewCount
    {
        result += submitted.shadowKeys[index * 3].count
    }

    return result
}

// A rippled ground lit by a low sun casts the shadow of its waves on itself, at the level error of
// its shadow casters, with casters moved away from the light by the error of their clusters. The
// casters' clusters cut on the GPU for the shadow views and drawn by indirect draws from the page
// pool, streamed from what the GPU's cut reads back, give the same pixels as those the CPU cuts
// and draws one by one. Every view seeds its casters from the shadow culling and the CPU queues no
// view of the cut. A classic level is chosen only if it is resident; the separate seeded-caster
// case exercises that choice explicitly.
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
    let draws   = shadowCutDraws(gpu, ref onGpu)
    let casters = draws.clusters
    Swag.require(culling.clusters and culling.shadowBuckets.count > 0, "the GPU cuts no shadow caster")
    Swag.require(casters > 0, "the GPU's cut draws no cluster in the shadow views")
    Swag.require(cpuCasters(ref onGpu) < cpuCasters(ref cpu), "the CPU still lists the casters the GPU cuts")
    Swag.require(draws.offsets > 0 and draws.unstepped == 0, "the GPU did not step its caster offsets like the CPU")
    Swag.require(culling.overflowCasters == 0, "a settled frame still lacks room for the casters' clusters")
    Swag.require(culling.cut.constants.viewCount == 0, "the CPU queues views of the cut")
    Swag.require(seededShadowViews(ref onGpu).views == onGpu.shadows.viewCount, "a shadow view does not seed its casters")
    Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the casters the GPU cuts shadow other pixels than those the CPU cuts")
    requireSameShadowDepth(gpu, ref cpu.shadows, ref onGpu.shadows, "cluster cut")
    let buckets = culling.shadowBuckets.count

    // The casters' distances from the light, which the GPU's cut writes for each cluster, move
    // pixels of the frame.
    onGpu.casterOffsets = false
    for _ in 2
    {
        expect onGpu.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let unmoved = expect Prism.readTarget(gpu, target)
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
    Console.printf("cluster shadows: % shadow buckets, % clusters and % classic casters drawn by the GPU's cut in the shadow views, % CPU casters against % on the CPU, % pixels shadowed, % moved by the casters' distances, the same pixels as the CPU's cut\n",
                   buckets,
                   casters,
                   draws.classic,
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
    for bucket in culling.shadowBuckets where bucket.level == NoLevel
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
    for _ in 2
    {
        expect meshed.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let unmoved = expect Prism.readTarget(gpu, target)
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

    // The same mesh pipelines must draw the new depth bias on the very next frame.
    meshed.casterOffsets = true
    let meshPipelines = meshed.meshPipelines.count()
    indexed.settings.shadows.depthBias = -1e8
    indexed.settings.shadows.slopeBias = 0
    meshed.settings.shadows.depthBias  = indexed.settings.shadows.depthBias
    meshed.settings.shadows.slopeBias  = indexed.settings.shadows.slopeBias
    expect indexed.render(ref world, camera, target, {0, 0, 0, 1})
    let biasedIndexed = expect Prism.readTarget(gpu, target)
    expect meshed.render(ref world, camera, target, {0, 0, 0, 1})
    let biasedMesh = expect Prism.readTarget(gpu, target)
    Swag.require(meshed.meshPipelines.count() == meshPipelines)
    Swag.require(biasedMesh.pixels.toSlice() == biasedIndexed.pixels.toSlice())
    Swag.require(biasedMesh.pixels.toSlice() != image.pixels.toSlice())
}

// A streamed scene retains the same image and shadow depth as a fresh draw of its resident cut,
// over several times the frames a cluster nothing asks for stays resident: the views drawn again
// now and then keep their casters, and a finer cut draws its views again as its clusters arrive.
#[Swag.TestTag("integration.renderer.vulkan")]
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

    var retaining = shadowClusterRenderer(gpu, ref scene, directory.toString(), true)
    retaining.retainShadowAtlas = true
    let draws = func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0
    for error in [1_f32, 0.25]
    {
        retaining.setMeshShadowLevelError(error)
        let image = drawSettledShadows(gpu, ref retaining, ref world, camera, target, draws)
        Swag.require(retaining.shadows.retainsViews(), "the shadow views were not retained")
        var retainedDepth, redrawnDepth: Array!{u8}
        expect gpu.readTextureBytes({retaining.shadows.atlas}, ref retainedDepth)
        retaining.dropRetainedShadows = true
        expect retaining.render(ref world, camera, target, {0, 0, 0, 1})
        let expected = expect Prism.readTarget(gpu, target)
        expect gpu.readTextureBytes({retaining.shadows.atlas}, ref redrawnDepth)
        Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the retained shadows differ from a fresh draw")
        Swag.require(retainedDepth.toSlice() == redrawnDepth.toSlice(), "the retained shadow depth differs from a fresh draw")

        // What the settling loaded and no view needs any more leaves within one retention. A needed
        // cluster that left would be loaded again when its views renew their demand.
        let loaded   = retaining.meshStreamingStats().loadedRegions
        var released = 0_u64
        var retained = 0_u32
        const Frames = 3 * MeshStreaming.RetainedPlans
        for frame in Frames
        {
            expect retaining.render(ref world, camera, target, {0, 0, 0, 1})
            let stats = retaining.meshStreamingStats()
            Swag.require(stats.loadedRegions == loaded, "a cluster of the retained casters left and came back")
            Swag.require(frame <= MeshStreaming.RetainedPlans + 8 or stats.releasedRegions == released, "the clusters of the retained casters leave")
            released = stats.releasedRegions
            retained += retaining.shadows.retainsViews() ? 1 : 0
            let next = expect Prism.readTarget(gpu, target)
            Swag.require(next.pixels.toSlice() == expected.pixels.toSlice(), "a retained shadow changes with nothing else")
        }

        Swag.require(retained > Frames * 9 / 10 and retained < Frames, "the settled shadow views are not retained, or never renew their demand")
    }

    // An instance that moves draws its shadows again.
    let still = expect Prism.readTarget(gpu, target)
    world.setTransform(world.instancesOf(0)[0], Matrix4x4.createTranslation({0.1, 0.05, 0}))
    let moved = drawSettledShadows(gpu, ref retaining, ref world, camera, target, draws)
    retaining.dropRetainedShadows = true
    expect retaining.render(ref world, camera, target, {0, 0, 0, 1})
    let expected = expect Prism.readTarget(gpu, target)
    Swag.require(moved.pixels.toSlice() == expected.pixels.toSlice() and moved.pixels.toSlice() != still.pixels.toSlice(), "the retained shadows of a moved instance differ")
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

// Returns the shadow views of the last frame of `renderer` that seed the casters the GPU's cut
// draws, how many of them are pages of a virtual shadow map, and the casters the CPU listed in
// those views.
func seededShadowViews(renderer: *const Renderer)->struct {views: u32, pages: u32, cpuCasters: u64}
{
    let submitted = ref renderer.frameSlots[renderer.frameSlot]
    var result: #returntype
    for index in renderer.shadows.viewCount where renderer.shadowClustersOf(index).count
    {
        result.views      += 1
        result.cpuCasters += submitted.shadowKeys[index * 3].count
        if renderer.shadows.views[index].paged
        {
            result.pages += 1
        }
    }

    return result
}

// Compares caster coverage and depth before camera rasterization and shading.
func requireSameShadowDepth(gpu: IDevice, cpu, seeded: *const ShadowMaps, phase = "settled")
{
    Swag.require(cpu.viewCount == seeded.viewCount)
    var cpuDepth, seededDepth: Array!{u8}
    expect gpu.readTextureBytes({cpu.atlas}, ref cpuDepth)
    expect gpu.readTextureBytes({seeded.atlas}, ref seededDepth)
    let cpuBytes    = cpuDepth.toSlice().buffer
    let seededBytes = seededDepth.toSlice().buffer
    for index in cpu.viewCount
    {
        let expected = cpu.views[index].tile
        let actual   = seeded.views[index].tile
        Swag.require(expected.size == actual.size)
        let rowBytes = expected.size * #sizeof(f32)
        for row in expected.size
        {
            let fromCpu    = ((expected.y + row) * cpu.atlasSize + expected.x) * #sizeof(f32)
            let fromSeeded = ((actual.y + row) * seeded.atlasSize + actual.x) * #sizeof(f32)
            Swag.require(Memory.compare(cpuBytes + fromCpu, seededBytes + fromSeeded, rowBytes) == 0,
                         Format.toString("shadow cascade % differs from the CPU cut during %", index, phase))
        }
    }
}

// A seeded shadow view may draw no clusters and many classic casters. Its classic indirect draw
// must still cover the same atlas depth as the CPU cut after an empty counted cluster draw.
#[Swag.TestTag("integration.renderer.vulkan.shadowclassic")]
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

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = writeWavesDocument(ref files, 144, 0.06)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world = shadowGrid(ref scene)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 40, pitch: Angle.fromDegrees(35)}

    var cpu = shadowClusterRenderer(gpu, ref scene, directory.toString(), false)
    discard drawSettledShadows(gpu, ref cpu, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    var onGpu = shadowClusterRenderer(gpu, ref scene, directory.toString(), true)
    discard drawSettledShadows(gpu, ref onGpu, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.shadowBuckets.count > 0)
    let draws = shadowCutDraws(gpu, ref onGpu)
    Swag.require(draws.classicAfterEmpty > 0 and draws.clusters > 0, "the cut draws no classic casters after an empty cluster bucket")
    requireSameShadowDepth(gpu, ref cpu.shadows, ref onGpu.shadows)
}

// Neither seeded nor CPU-queued casters allocate commands for page chunks
// that have no page of their primitives. Both still match the CPU shadow depth.
#[Swag.TestTag("integration.renderer.vulkan.shadowchunks")]
#test
{
    const OtherChunks = 16_u32
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path   = writeWavesDocument(ref files, 144, 0.06)
    var scene  = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let second = scene.meshes[0].primitives[0]
    scene.meshes[0].primitives.add(second)
    let world  = shadowGrid(ref scene)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 40, pitch: Angle.fromDegrees(35)}

    var cpu = shadowClusterRenderer(gpu, ref scene, directory.toString(), false)
    discard drawSettledShadows(gpu, ref cpu, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)

    var onGpu = shadowClusterRenderer(gpu, ref scene, directory.toString(), true)
    let ready = func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.shadowBuckets.count > 0
    discard drawSettledShadows(gpu, ref onGpu, ref world, camera, target, ready)
    let first = onGpu.clusterPages.chunks.count
    for _ in OtherChunks
    {
        let buffer     = expect gpu.createBuffer({size: 64, usage: .Storage | .Index}, [])
        let descriptor = expect gpu.createBufferDescriptor(buffer, 0, 0)
        onGpu.clusterPages.chunks.add({words: buffer, storage: descriptor, pages: 1})
    }

    let culling = ref onGpu.viewState.gpuCulling
    var foreign = 0_u64
    for seeded in [true, false]
    {
        onGpu.settings.gpuShadowCulling = seeded
        discard drawSettledShadows(gpu, ref onGpu, ref world, camera, target, ready)
        Swag.require(onGpu.viewState.shadowCulling.seedsCut == seeded)
        Swag.require((culling.cut.constants.viewCount == 0) == seeded)
        if seeded
        {
            Swag.require(culling.seeds[0].shadow != Shading.CutNone and culling.seeds[0].shadow == culling.seeds[1].shadow)
        }

        Swag.require(shadowClusterDraws(gpu, ref onGpu) > 0)
        requireSameShadowDepth(gpu, ref cpu.shadows, ref onGpu.shadows, seeded ? "seeded chunks" : "queued chunks")
        var unused = 0_u64
        for bucket in culling.shadowBuckets where bucket.chunk != ClusterPagePool.NoChunk and bucket.chunk >= first
        {
            unused += cast(u64, bucket.capacity) * (GpuClusterCut.ArgumentWords + 2) * #sizeof(u32)
        }

        let used = culling.cut.frames[culling.cut.current].used * #sizeof(u32)
        Console.printf("shadow chunks: seeded %, % bytes of cut data, % bytes reserved in % unrelated chunks\n", seeded, used, unused, OtherChunks)
        foreign += unused
    }

    Swag.require(foreign == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// The GPU seeds the casters of a grid of rippled grounds in every shadow view (std.prism.098).
// It draws each caster's clusters or cheaper classic level. Its shadow depth matches the CPU's,
// which cuts and draws each caster individually. Once the GPU demand settles, its buffers shrink
// to the space those casters need.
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

    var cpu = shadowClusterRenderer(gpu, ref scene, directory.toString(), false)
    discard drawSettledShadows(gpu, ref cpu, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    Swag.require(cpuCasters(ref cpu) > 0, "the CPU lists no caster: the test shows nothing")

    var onGpu = shadowClusterRenderer(gpu, ref scene, directory.toString(), true)
    discard drawSettledShadows(gpu, ref onGpu, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.shadowBuckets.count > 0)
    let culling = ref onGpu.viewState.gpuCulling
    let views   = seededShadowViews(ref onGpu)
    let draws   = shadowCutDraws(gpu, ref onGpu)
    Swag.require(culling.seeded and culling.seeds[0].shadow != Shading.CutNone, "the shadow culling seeds no caster of the cut")
    Swag.require(views.views == onGpu.shadows.viewCount and draws.clusters > 0, "the seeded casters draw no cluster")
    Swag.require(draws.classic > 0, "no seeded caster draws its classic level: the test shows nothing of the gate")
    Swag.require(draws.unstepped == 0, "the seeded casters did not step their offsets like the CPU")
    Swag.require(views.cpuCasters == 0, "the CPU lists casters in the views that seed them")
    Swag.require(culling.cut.constants.viewCount == 0, "the CPU queues views of the cut")
    Swag.require(culling.overflowCasters == 0, "a settled frame still lacks room for the casters' clusters")
    requireSameShadowDepth(gpu, ref cpu.shadows, ref onGpu.shadows, "settled")
    Console.printf("seeded cluster shadows: % shadow views seed their casters, % clusters and % classic casters drawn, % views of the cut queued, % CPU casters against % on the CPU, the same shadow depth as the CPU's cut\n",
                   views.views,
                   draws.clusters,
                   draws.classic,
                   culling.cut.constants.viewCount,
                   cpuCasters(ref onGpu),
                   cpuCasters(ref cpu))

    // No code of the CPU measures, cuts or queues a streamed draw, of the camera or of a caster.
    let before = onGpu.viewState.gpuCulling.cpuClusterDraws
    for _ in 12
    {
        expect onGpu.render(ref world, camera, target, {0, 0, 0, 1})
    }

    Swag.require(onGpu.viewState.gpuCulling.cpuClusterDraws == before, "the CPU measures, cuts or queues streamed draws in a frame the GPU cuts")

    // The room of the casters' clusters starts with a few clusters per view, and grows to what they
    // ask for: far from every cluster of a few instances.
    let streaming = unwrap onGpu.meshStreaming
    let clusters  = cast(u64, streaming.meshes[streaming.byPrimitive[0]].clusters.clusters.count)
    let start     = Math.min(clusters, GpuCulling.LeastCasterRoom) * onGpu.viewState.gpuCulling.startCasters
    let room      = onGpu.viewState.gpuCulling.casterRooms[0].room
    Console.printf("seeded cluster shadows: % CPU cluster draws over 12 frames against % on the CPU; room for % caster clusters per view at first, % once settled\n",
                   onGpu.viewState.gpuCulling.cpuClusterDraws - before,
                   cpu.viewState.gpuCulling.cpuClusterDraws,
                   start,
                   room)
    Swag.require(room >= start and room < clusters * onGpu.viewState.gpuCulling.startCasters, "the room of the casters does not follow what they ask for")
    Swag.require(onGpu.viewState.gpuCulling.overflowCasters == 0, "the room of the casters shrinks below what they ask for")

    // A replacement header can arrive while the current classic levels and root are still resident.
    onGpu.finishFrames()
    let pendingStream = onGpu.meshStreaming
    let mesh          = ref pendingStream.meshes[pendingStream.byPrimitive[0]]
    let levelCount    = mesh.levels.count
    Swag.require(levelCount == onGpu.primitives[0].levelCount)
    let extraLevel = mesh.levels.back()
    mesh.levels.add(extraLevel)
    expect onGpu.render(ref world, camera, target, {0, 0, 0, 1})
    onGpu.finishFrames()
    Swag.require(mesh.levels.count != onGpu.primitives[0].levelCount)
    mesh.levels.resize(levelCount)
    let pending = seededShadowViews(ref onGpu)
    Swag.require(pending.views == 0 and cpuCasters(ref onGpu) > 0,
                 "a caster with a pending classic layout disappeared from both shadow paths")

    expect onGpu.render(ref world, camera, target, {0, 0, 0, 1})
    let restored = seededShadowViews(ref onGpu)
    Swag.require(restored.views > 0 and restored.views == onGpu.shadows.viewCount and restored.cpuCasters == 0)
    requireSameShadowDepth(gpu, ref cpu.shadows, ref onGpu.shadows, "restored classic layout")

    // Retire the root after the previous frame has published its seed filter.
    // The classic level remains resident throughout the transition.
    cpu.finishFrames()
    onGpu.finishFrames()
    let cpuStream = unwrap cpu.meshStreaming
    let gpuStream = unwrap onGpu.meshStreaming
    let cpuIndex  = cpuStream.byPrimitive[0]
    let gpuIndex  = gpuStream.byPrimitive[0]
    cpu.retireMeshClusters(cpuStream, cpuIndex)
    onGpu.retireMeshClusters(gpuStream, gpuIndex)

    // Hold page re-admission for the fallback comparison. The classic levels can still draw.
    cpuStream.meshes[cpuIndex].clustersFailed = true
    gpuStream.meshes[gpuIndex].clustersFailed = true
    Swag.require(not onGpu.seedsClusterCut(0) and onGpu.primitives[0].indexCount > 0)

    // Both renderers have the coarsest classic level, but only one may have prepared its optional
    // distant tail. Compare the same geometry through the retirement frame, then restore both tails.
    let cpuCoarsest = cpu.primitives[0].levelFirst + cpu.primitives[0].levelCount - 1
    let gpuCoarsest = onGpu.primitives[0].levelFirst + onGpu.primitives[0].levelCount - 1
    let cpuDistant = cpu.meshLevels[cpuCoarsest].distantCount
    let gpuDistant = onGpu.meshLevels[gpuCoarsest].distantCount
    cpu.meshLevels[cpuCoarsest].distantCount = 0
    onGpu.meshLevels[gpuCoarsest].distantCount = 0

    // Fix the fallback at the coarsest classic level, which is already resident in both renderers.
    cpu.setMeshLevelError(1e6)
    cpu.setMeshShadowLevelError(1e6)
    onGpu.setMeshLevelError(1e6)
    onGpu.setMeshShadowLevelError(1e6)
    cpu.dropRetainedShadows = true
    onGpu.dropRetainedShadows = true
    expect cpu.render(ref world, camera, target, {0, 0, 0, 1})
    let classic = expect Prism.readTarget(gpu, target)
    expect onGpu.render(ref world, camera, target, {0, 0, 0, 1})
    let evicted = expect Prism.readTarget(gpu, target)
    let stale = unwrap onGpu.frameSlots[onGpu.frameSlot].camera.clusterSeeds
    Swag.require(stale.seeds[0] and not onGpu.seedsClusterCut(0), "the fallback frame did not use the old seed")
    Swag.require(onGpu.drawnTriangles > 0 and evicted.pixels.toSlice() == classic.pixels.toSlice(),
                 "the camera lost coverage after the seeded root was retired")
    Swag.require(seededShadowViews(ref onGpu).views == 0 and cpuCasters(ref onGpu) > 0,
                 "the shadow views lost the classic casters of the retired root")
    requireSameShadowDepth(gpu, ref cpu.shadows, ref onGpu.shadows, "root retirement")

    cpu.meshLevels[cpuCoarsest].distantCount = cpuDistant
    onGpu.meshLevels[gpuCoarsest].distantCount = gpuDistant
    cpuStream.meshes[cpuIndex].clustersFailed = false
    gpuStream.meshes[gpuIndex].clustersFailed = false
    cpu.setMeshLevelError(1)
    cpu.setMeshShadowLevelError(1)
    onGpu.setMeshLevelError(1)
    onGpu.setMeshShadowLevelError(1)
    discard drawSettledShadows(gpu, ref cpu, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    discard drawSettledShadows(gpu, ref onGpu, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.shadowBuckets.count > 0)
    Swag.require(seededShadowViews(ref onGpu).views > 0 and shadowCutDraws(gpu, ref onGpu).clusters > 0)
    requireSameShadowDepth(gpu, ref cpu.shadows, ref onGpu.shadows, "root re-admission")
}

// Draws every page of the virtual shadow maps of `renderer` again, until a frame draws none, and
// returns that frame with the most shadow views that seeded their casters in a frame.
func drawPagesAgain(gpu: IDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)->struct {image: Pixel.Image, seeded: u32, bins: u32}
{
    var result: #returntype
    renderer.shadows.virtual.invalidateDrawn()
    for _ in 32
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
        result.seeded = Math.max(result.seeded, seededShadowViews(renderer).pages)
        result.bins   = Math.max(result.bins, renderer.shadows.virtual.binJobs)
        discard expect Prism.readTarget(gpu, target)
        let stats = renderer.virtualShadowStats()
        if stats.primed != 0 and stats.drawn == 0
        {
            break
        }
    }

    result.image = expect Prism.readTarget(gpu, target)
    return result
}

// Returns a scene of the rippled ground cooked into a new directory, with a world of it lit by a
// low sun and a camera over it.
func pagedWaves(files: *DocumentFiles)->struct {scene: Scene, world: RenderWorld, camera: OrbitCamera}
{
    var result: #returntype
    let path = writeWavesDocument(files, 144, 0.06)
    result.scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    result.world.extract(ref result.scene)
    discard result.world.addLight({kind: .Directional, intensity: 2}, Matrix4x4.createLookAt({0, 0, 0}, {0.4, -1, 0.2}, {0, 1, 0}).inverted())
    result.camera.distance    = 1.5
    result.camera.sceneRadius = 2
    result.camera.orbit(Angle.fromDegrees(20), Angle.fromDegrees(60))
    return result
}

// Draws the pages of the virtual shadow maps of `renderer` once its clusters settle under the
// cascades, then every page again, and returns that last frame.
func settlePages(gpu: IDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)->struct {image: Pixel.Image, seeded: u32, bins: u32}
{
    renderer.settings.shadows.virtual.enabled = false
    let cuts = func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.shadowBuckets.count > 0 or renderer.meshStreamingStats().drawnRegions > 0
    discard drawSettledShadows(gpu, renderer, world, camera, target, cuts)
    renderer.settings.shadows.virtual.enabled = true
    discard drawPagesAgain(gpu, renderer, world, camera, target)
    return drawPagesAgain(gpu, renderer, world, camera, target)
}

// The pages of the virtual shadow maps are shadow views like the cascades: the casters of the
// rippled ground are seeded in the pages the frame draws, each deciding on the GPU between its
// clusters and its classic level. Once its clusters settle, the renderer draws every page again:
// the same pages are asked for and resident as when the CPU cuts the casters, and the pixels are
// the same.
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
    var waves = pagedWaves(ref files)

    var onGpu  = shadowClusterRenderer(gpu, ref waves.scene, directory.toString(), true, virtual: true)
    let seeded = settlePages(gpu, ref onGpu, ref waves.world, waves.camera, target)
    let pages  = onGpu.virtualShadowStats()
    Swag.require(pages.primed != 0 and pages.resident > 0, "the frame shadows through no page: the test shows nothing")
    Swag.require(seeded.seeded > 0, "the shadow culling seeds no caster in the pages")
    Swag.require(onGpu.viewState.gpuCulling.cut.constants.viewCount == 0, "the CPU queues views of the cut in the pages")

    var cpu      = shadowClusterRenderer(gpu, ref waves.scene, directory.toString(), false, virtual: true)
    let expected = settlePages(gpu, ref cpu, ref waves.world, waves.camera, target)
    let stats    = cpu.virtualShadowStats()
    Swag.require(stats.requested == pages.requested and stats.resident == pages.resident, "the seeded casters change the pages asked for or resident")
    Swag.require(seeded.image.pixels.toSlice() == expected.image.pixels.toSlice(), "the casters seeded in the pages shadow other pixels than those the CPU cuts")
    if gpu.features().meshShaders and gpu.features().storageBuffers
    {
        var mesh   = shadowClusterRenderer(gpu, ref waves.scene, directory.toString(), true, meshShaders: true, virtual: true)
        let binned = settlePages(gpu, ref mesh, ref waves.world, waves.camera, target)
        Swag.require(binned.bins > 0, "no level distributed its clusters to pages")
        Swag.require(binned.image.pixels.toSlice() == expected.image.pixels.toSlice(), "the compact mesh task lists change the shadowed pixels")
    }

    Console.printf("seeded cluster pages: % pages asked for, % resident, up to % pages seed their casters in a frame, the same pixels as the CPU's casters\n",
                   stats.requested,
                   stats.resident,
                   seeded.seeded)
}

// The view of a group of page slots of a virtual shadow map, which draws the casters of a level,
// is known by its light and level ([[ShadowView.key]]), not by its index among the frame's views,
// which changes as levels gain or lose slots. While the camera moves over the rippled ground, a
// level drawn in several frames keeps its key, no two views of a frame share a key, and every
// frame's views seed their casters, none queued on the CPU; once the camera stops, the frame
// equals the CPU's.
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
        Console.printf("cluster page keys: no indirect draws with a count, compute or sampled depth, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var waves = pagedWaves(ref files)

    // The camera slides along the ground, frame after frame, drawing the pages it reaches.
    var onGpu = shadowClusterRenderer(gpu, ref waves.scene, directory.toString(), true, virtual: true)
    discard settlePages(gpu, ref onGpu, ref waves.world, waves.camera, target)
    var camera = waves.camera
    var keys: HashTable!{u64, u64}
    var moved, pages, seeded = 0_u32
    for step in 24
    {
        camera.target = {cast(f32, step) * 0.05, 0, cast(f32, step) * -0.03}
        onGpu.shadows.virtual.invalidateDrawn()
        expect onGpu.render(ref waves.world, camera, target, {0, 0, 0, 1})
        var frame: HashTable!{u64, bool}
        for index in onGpu.shadows.viewCount where onGpu.shadows.views[index].paged
        {
            let key = onGpu.shadows.views[index].key
            Swag.require(key & ShadowView.PageKey != 0, "a view of a level is keyed as a view of the atlas")
            Swag.require(not frame.contains(key), "two views of levels of a frame share a key")
            frame.add(key, true)
            if let found = keys.tryFind(key) where found.value != index
            {
                moved += 1
            }

            keys.add(key, index)
            pages += 1
            if onGpu.shadowClustersOf(index).count
            {
                seeded += 1
            }
        }

        Swag.require(onGpu.viewState.gpuCulling.cut.constants.viewCount == 0, "the CPU queues views of the cut while the camera moves")
    }

    Swag.require(pages > 0 and seeded == pages, "a view of a level of the moving camera does not seed its casters")
    Swag.require(cast(u64, pages) > keys.count, "no view of a level kept its key across frames: the test shows nothing")

    let image = drawPagesAgain(gpu, ref onGpu, ref waves.world, camera, target)
    var cpu   = shadowClusterRenderer(gpu, ref waves.scene, directory.toString(), false, virtual: true)
    discard settlePages(gpu, ref cpu, ref waves.world, waves.camera, target)
    var path = waves.camera
    for step in 24
    {
        path.target = {cast(f32, step) * 0.05, 0, cast(f32, step) * -0.03}
        expect cpu.render(ref waves.world, path, target, {0, 0, 0, 1})
    }

    let expected = drawPagesAgain(gpu, ref cpu, ref waves.world, camera, target)
    Swag.require(image.image.pixels.toSlice() == expected.image.pixels.toSlice(), "the pages of the moved camera shadow other pixels than the CPU's")
    Console.printf("cluster page keys: % views of levels drawn over 24 frames under % keys, % kept their key under another index, all seeded, the same pixels as the CPU's once the camera stops\n", pages, keys.count, moved)
}

// The room of the seeded casters in the cut comes from what earlier frames asked for. With none
// to start from, the first frames find no room for any caster's clusters or values: each such
// caster draws its classic level instead, so no caster goes missing, and counts as such. The
// frames that read it back grow the room and draw the pages again, and the renderer settles on
// the CPU's pixels with no caster short of room.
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
        Console.printf("cluster caster room: no indirect draws with a count, compute or sampled depth, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var waves = pagedWaves(ref files)

    var onGpu = shadowClusterRenderer(gpu, ref waves.scene, directory.toString(), true, virtual: true)
    onGpu.viewState.gpuCulling.startCasters = 0

    // The pages can already hold classic depths when the cluster root becomes resident.
    // Ask those pages to draw once with the seeded casters and the constrained room.
    var refreshed = false
    let draw = func|ref onGpu, ref waves, gpu, target, ref refreshed|()->bool
    {
        expect onGpu.render(ref waves.world, waves.camera, target, {0, 0, 0, 1})
        discard expect Prism.readTarget(gpu, target)
        if onGpu.viewState.gpuCulling.overflowCasters
        {
            return true
        }

        if not refreshed and onGpu.seedsClusterCut(0) and onGpu.virtualShadowStats().primed
        {
            onGpu.shadows.virtual.invalidateDrawn()
            refreshed = true
        }

        return false
    }

    Threading.waitUntil("seeded virtual casters reach their bounded room", draw)
    let short   = onGpu.viewState.gpuCulling.overflowCasters
    let classic = onGpu.viewState.gpuCulling.classicCasters

    // A caster whose clusters cost more than its classic level draws that level without lacking room,
    // and how many do depends on what the streaming made resident by the frame read back: the
    // casters short of room are among those drawn at their classic level.
    Swag.require(short > 0 and short <= classic, "the casters short of room do not all draw their classic level")
    Swag.require(onGpu.viewState.gpuCulling.overflows > 0, "no frame lacked room: the test shows nothing")

    let image = settlePages(gpu, ref onGpu, ref waves.world, waves.camera, target)
    Swag.require(onGpu.viewState.gpuCulling.overflowCasters == 0, "the room of the casters does not grow to what they ask for")
    Swag.require(onGpu.viewState.gpuCulling.casterPool.measured() and onGpu.viewState.gpuCulling.casterRooms.count > 0, "the room of the casters was not measured")

    var cpu      = shadowClusterRenderer(gpu, ref waves.scene, directory.toString(), false, virtual: true)
    let expected = settlePages(gpu, ref cpu, ref waves.world, waves.camera, target)
    Swag.require(image.image.pixels.toSlice() == expected.image.pixels.toSlice(), "the casters once short of room shadow other pixels than the CPU's")
    Console.printf("cluster caster room: % casters short of room drew their classic level, % frames lacked room, then room for % percent of the casters' values and the CPU's pixels\n",
                   short,
                   onGpu.viewState.gpuCulling.overflows,
                   onGpu.viewState.gpuCulling.casterPool.room * 100 / MeasuredRoom.Whole)
}

// Copies the root bytes as a reader of the packed cluster pool.
func queueClusterRootRead(gpu: IDevice, pages: BufferHandle, place: ClusterPagePlace, readback: BufferHandle, offset: u64)->SubmitTicket
{
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(pages, .AnyRead, .CopySource))
    commands.copyBuffer(pages, place.byteOffset(), readback, offset, place.bytes)
    commands.barrier(Barrier.ofBuffer(pages, .CopySource, .AnyRead))
    return expect submitList(gpu, ref commands)
}

// Two outstanding native reads keep the retired root's bytes alive. Both of
// the previously seeded cameras can then draw from the classic mesh.
#[Swag.TestTag("integration.renderer.vulkan.clusterrootoverlap")]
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

    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.06)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world = shadowGrid(ref scene)
    let cameras: [2] OrbitCamera = [{distance: 24, sceneRadius: 40, pitch: Angle.fromDegrees(35)},
                                    {target: {3, 0, -3}, distance: 18, sceneRadius: 40, pitch: Angle.fromDegrees(48)}]

    var renderer = shadowClusterRenderer(gpu, ref scene, directory.toString(), true)
    renderer.settings.shadows.atlasSize    = 512
    renderer.settings.shadows.cascadeSize = 256
    var views: [2] RenderView
    defer
    {
        for view in views
        {
            renderer.destroyView(view.view)
            gpu.destroyTarget(view.target)
        }
    }

    for ref view, index in views
    {
        deref view = {view: renderer.createView(), camera: cameras[index],
                      target: expect gpu.createTarget({width: 96, height: 96}),
                      settings: renderer.settings, background: {0, 0, 0, 1}}
    }

    discard drawSettledShadows(gpu, ref renderer, ref world, cameras[0], views[0].target,
                               func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.shadowBuckets.count > 0)
    renderer.finishFrames()
    for _ in 4
    {
        expect renderer.renderViews(ref world, views)
    }

    for view in views
    {
        let state = unwrap renderer.stateOf(view.view)
        Swag.require(state.gpuCulling.seeded and state.gpuCulling.shadowBuckets.count > 0)
        discard expect Prism.readTarget(gpu, view.target)
    }

    let streaming = unwrap renderer.meshStreaming
    let meshIndex = streaming.byPrimitive[0]
    let mesh      = ref streaming.meshes[meshIndex]
    let root      = mesh.clusters.groups.back().firstChild
    let place     = mesh.clusters.clusters[root].place
    Swag.require(place.chunk != ClusterPagePool.NoChunk)
    let pages = renderer.clusterPages.chunks[place.chunk].words

    let bytes = place.bytes
    let readback = expect gpu.createBuffer({size: bytes * 3, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    expect gpu.wait(queueClusterRootRead(gpu, pages, place, readback, 0))

    var read = struct {pages: BufferHandle, place: ClusterPagePlace, result: BufferHandle}{pages, place, readback}
    expect Gpu.Diagnostics.withGatedGraphicsQueue(device, func|device, ref renderer, ref read|()
    {
        let gpu: IDevice = device
        let first  = queueClusterRootRead(gpu, read.pages, read.place, read.result, read.place.bytes)
        let second = queueClusterRootRead(gpu, read.pages, read.place, read.result, read.place.bytes * 2)
        Swag.require(not gpu.isComplete(first) and not gpu.isComplete(second))

        let live      = unwrap renderer.meshStreaming
        let meshIndex = live.byPrimitive[0]
        renderer.retireMeshClusters(live, meshIndex)
        live.meshes[meshIndex].clustersFailed = true
        Swag.require(device.bufferAwaitingRetirement(read.pages) and not renderer.seedsClusterCut(0))
        Swag.require(renderer.primitives[0].indexCount > 0, "root retirement removed the classic draw")
        Swag.require(not gpu.isComplete(first) and not gpu.isComplete(second), "the root was retired after its readers completed")
    })

    expect gpu.invalidateBuffer(readback, 0, bytes * 3)
    let mapped = expect gpu.mapBuffer(readback)
    Swag.require(mapped[until bytes] == mapped[bytes until bytes * 2])
    Swag.require(mapped[until bytes] == mapped[bytes * 2 until bytes * 3])
    Console.printf("root overlap: both queued reads retained the original % bytes\n", bytes)

    renderer.setMeshLevelError(1e6)
    renderer.setMeshShadowLevelError(1e6)
    // Compare the same coarsest classic geometry even if one cook has already built
    // its optional distant tail and the other has not.
    let gpuCoarsest = renderer.primitives[0].levelFirst + renderer.primitives[0].levelCount - 1
    renderer.meshLevels[gpuCoarsest].distantCount = 0
    renderer.dropRetainedShadows = true
    expect renderer.renderViews(ref world, views)
    var classic: [2] Pixel.Image
    for view, index in views
    {
        classic[index] = expect Prism.readTarget(gpu, view.target)
        let state = unwrap renderer.stateOf(view.view)
        Swag.require(state.drawnTriangles > 0 and not state.shadowCulling.seedsCut)
    }

    // Compare each camera and its cascade atlas with the synchronous CPU classic draw.
    var cpu = shadowClusterRenderer(gpu, ref scene, directory.toString(), false)
    cpu.settings.shadows.atlasSize    = 512
    cpu.settings.shadows.cascadeSize = 256
    cpu.setMeshLevelError(1e6)
    cpu.setMeshShadowLevelError(1e6)
    let cpuStream = unwrap cpu.meshStreaming
    let cpuIndex  = cpuStream.byPrimitive[0]
    cpuStream.meshes[cpuIndex].clustersFailed = true
    for view, index in views
    {
        discard drawSettledShadows(gpu, ref cpu, ref world, cameras[index], view.target,
                                   func(renderer: *Renderer)->bool => renderer.drawnTriangles > 0)
        let cpuCoarsest = cpu.primitives[0].levelFirst + cpu.primitives[0].levelCount - 1
        cpu.meshLevels[cpuCoarsest].distantCount = 0
        expect cpu.render(ref world, cameras[index], view.target, {0, 0, 0, 1})
        let expected = expect Prism.readTarget(gpu, view.target)
        Swag.require(classic[index].pixels.toSlice() == expected.pixels.toSlice(), "the camera's fallback differs from its CPU classic draw")
        let state = unwrap renderer.stateOf(view.view)
        requireSameShadowDepth(gpu, ref cpu.shadows, ref state.shadows, "root retired with two pending readers")
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
