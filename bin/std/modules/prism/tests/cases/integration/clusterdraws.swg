#global private

using Core, Core.Math

// Returns a renderer of the uploaded `scene` that streams its meshes from the packs it cooks into
// `directory`, culls on the GPU when `gpuCulling` is set, draws its opaque surfaces through the
// visibility buffer when `visibility` is set, and draws without the screen-space passes or
// shadows, with a linear output.
func clusterRenderer(gpu: IDevice, scene: *const Scene, directory: string, gpuCulling: bool, levelError: f32, visibility = false)->Renderer
{
    var result = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    result.settings.toneMapper       = .Clamp
    result.settings.solarSky.enabled = false
    result.settings.shadows.enabled  = false
    result.settings.gpuCulling       = gpuCulling
    result.settings.visibilityBuffer = visibility
    result.settings.samples          = visibility ? 1 : result.settings.samples
    expect result.upload(scene)
    result.setMeshLevelError(levelError)
    result.setMeshLevelFade(0)
    return result
}

// Draws the waves streamed cluster by cluster through `camera` until `done` holds and a settled
// run of frames loads and releases no cluster, then `settle` more frames, and returns the last
// frame.
func drawClusters(gpu: IDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, settle: u32, done: func(*Renderer)->bool)->Pixel.Image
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

    for settle
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }

    return expect gpu.readTarget(target)
}

// The camera's clusters cut on the GPU and drawn by indirect draws from the page pool cover the
// same pixels as those the CPU cuts and draws one by one, from up close at full detail and from
// afar, where the cut mixes levels and the GPU decides against the classic level from the
// indices it counted in earlier frames. The clusters stream from the demand the GPU's cut reads
// back, which the CPU no longer measures.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("cluster draws: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    let cameras: [2] OrbitCamera = [{target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)},
                                    {target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(40)}]
    let errors: [2] f32 = [0, 1]
    var drawn           = 0_u64
    var resident        = 0_u64
    var measured        = 0_u64
    for camera, index in cameras
    {
        var cpu      = clusterRenderer(gpu, ref scene, directory.toString(), false, errors[index])
        let expected = drawClusters(gpu, ref cpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
        let regions  = cpu.meshStreamingStats().drawnRegions
        Swag.require(regions > 0, "the CPU draws no cluster: the test shows nothing")

        var onGpu   = clusterRenderer(gpu, ref scene, directory.toString(), true, errors[index])
        let image   = drawClusters(gpu, ref onGpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
        let culling = ref onGpu.viewState.gpuCulling
        Swag.require(culling.clusters and culling.buckets.count > 0, "the GPU cuts no cluster")
        Swag.require(onGpu.meshStreamingStats().drawnRegions == 0, "the CPU still draws clusters")
        Swag.require(culling.demanding.count > 0, "the CPU still measures the clusters the GPU cuts")
        Swag.require(culling.seeded and culling.cut.constants.viewCount == 0, "the CPU still queues the camera's view of the cut")
        Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the clusters the GPU draws differ from those the CPU draws")
        drawn    += regions
        resident += onGpu.meshStreamingStats().residentRegions
        measured += cpu.meshStreamingStats().residentRegions
    }

    Console.printf("cluster draws: % clusters drawn by the CPU, the same pixels from the GPU's cut; % clusters resident from the GPU's demand, % from the CPU's\n", drawn, resident, measured)
}

// Returns how many pixels of `a` and `b` differ, and the largest difference of one channel.
func pixelDifference(a, b: Pixel.Image)->{pixels: u32, largest: s32}
{
    var result: #returntype
    for y in a.height
    {
        for x in a.width
        {
            let left  = a.pixelColor(x, y)
            let right = b.pixelColor(x, y)
            let red   = Math.abs(cast(s32, left.r) - right.r)
            let green = Math.abs(cast(s32, left.g) - right.g)
            let blue  = Math.abs(cast(s32, left.b) - right.b)
            let most  = Math.max(red, Math.max(green, blue))
            if most
            {
                result.pixels  += 1
                result.largest = Math.max(result.largest, most)
            }
        }
    }

    return result
}

// Through the visibility buffer, the clusters the GPU cuts are drawn into the buffer and resolved
// there, from up close and from afar: the frame matches the one whose clusters the CPU cuts and
// draws one by one through the same buffer, and the forward frame of the GPU's cut. With their
// small triangles rasterized in compute, the cut's clusters leave the visibility pass for the
// software rasterization and its hardware tail, and the frame stays the same.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount or not gpu.features().primitiveIds
    {
        Console.printf("cluster draws through the visibility buffer: no indirect draws with a count or primitive identifiers\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    let cameras: [2] OrbitCamera = [{target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)},
                                    {target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(40)}]
    let errors: [2] f32 = [0, 1]
    let gpuCut = func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0
    for camera, index in cameras
    {
        var cpu      = clusterRenderer(gpu, ref scene, directory.toString(), false, errors[index], true)
        let expected = drawClusters(gpu, ref cpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
        Swag.require(cpu.meshStreamingStats().drawnRegions > 0, "the CPU draws no cluster: the test shows nothing")

        var forward = clusterRenderer(gpu, ref scene, directory.toString(), true, errors[index])
        forward.settings.samples = 1
        let shaded = drawClusters(gpu, ref forward, ref world, camera, target, 4, gpuCut)

        var onGpu   = clusterRenderer(gpu, ref scene, directory.toString(), true, errors[index], true)
        let image   = drawClusters(gpu, ref onGpu, ref world, camera, target, 4, gpuCut)
        let culling = ref onGpu.viewState.gpuCulling
        Swag.require(culling.clusters and culling.buckets.count > 0, "the GPU cuts no cluster through the visibility buffer")
        Swag.require(livePasses(ref onGpu, "visibility") == 1 and livePasses(ref onGpu, "depth prepass") == 0)
        for bucket in culling.buckets
        {
            Swag.require(bucket.resolve != PipelineCache.Missing, "a bucket of clusters is not resolved")
        }

        let againstCpu     = pixelDifference(expected, image)
        let againstForward = pixelDifference(shaded, image)
        Console.printf("cluster draws through the visibility buffer, camera %: % pixels differ from the CPU's cut by at most % codes, % from the forward frame by at most %\n",
                       index,
                       againstCpu.pixels,
                       againstCpu.largest,
                       againstForward.pixels,
                       againstForward.largest)
        Swag.require(againstCpu.largest <= 4 and againstCpu.pixels * 200 <= 96 * 96)
        Swag.require(againstForward.largest <= 4 and againstForward.pixels * 200 <= 96 * 96)

        let features = gpu.features()
        if not features.fragmentInt64Atomics or not features.compute
        {
            continue
        }

        var software = clusterRenderer(gpu, ref scene, directory.toString(), true, errors[index], true)
        software.settings.softwareRaster = true
        let rasterized = drawClusters(gpu, ref software, ref world, camera, target, 4, gpuCut)
        let cut        = ref software.viewState.gpuCulling
        var computed   = 0_u64
        for bucket in cut.buckets where bucket.software
        {
            computed += 1
        }

        let againstHardware = pixelDifference(image, rasterized)
        Console.printf("cluster draws rasterized in compute, camera %: % of % buckets in compute, % pixels differ from the hardware buffer by at most % codes\n",
                       index,
                       computed,
                       cut.buckets.count,
                       againstHardware.pixels,
                       againstHardware.largest)
        Swag.require(cut.clusters and computed > 0 and computed == cut.buckets.count)
        Swag.require(livePasses(ref software, "visibility raster") == 1 and livePasses(ref software, "visibility merge") == 1)
        Swag.require(againstHardware.pixels == 0)
    }
}

// Returns the camera draws of `renderer`'s last frame that draw primitive `primitive`.
func cameraDrawsOf(renderer: *const Renderer, primitive: u32)->u64
{
    var result = 0_u64
    for item in renderer.drawItems where item.primitive == primitive
    {
        result += 1
    }

    return result
}

// A grid of instances of a deep hierarchy, seen from afar, is cut on the GPU from the instances
// its culling keeps (std.prism.098): no camera draw of the streamed primitive reaches the CPU, the
// CPU queues no view of the cut, and the frame matches the one whose clusters the CPU cuts and
// draws instance by instance. The traversal of each view visits only the groups it refines and
// the groups below them, a small share of the groups of every instance in view.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("seeded cluster cut: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    // 12 rows and columns of instances 3 units apart, none over the first one.
    for row in 12
    {
        for column in 12
        {
            let x = cast(f32, column) * 3 - 16.5
            let z = cast(f32, row) * 3 - 16.5
            discard world.add(0, Matrix4x4.createTranslation({x, 0, z}))
        }
    }

    let camera   = OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 40, pitch: Angle.fromDegrees(35)}
    var cpu      = clusterRenderer(gpu, ref scene, directory.toString(), false, 1)
    let expected = drawClusters(gpu, ref cpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    let regions  = cpu.meshStreamingStats().drawnRegions
    Swag.require(regions > 0, "the CPU draws no cluster: the test shows nothing")

    var onGpu   = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
    let image   = drawClusters(gpu, ref onGpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
    let culling = ref onGpu.viewState.gpuCulling
    Swag.require(culling.clusters and culling.seeded and culling.buckets.count > 0, "the instance culling seeds no view of the cut")
    Swag.require(culling.cut.constants.viewCount == 0, "the CPU queues views of the cut")
    Swag.require(cameraDrawsOf(ref onGpu, 0) == 0, "camera draws of the seeded primitive reach the CPU")
    Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the clusters the seeded views draw differ from those the CPU draws")

    let streaming = unwrap onGpu.meshStreaming
    let groups    = streaming.meshes[streaming.byPrimitive[0]].clusters.groups.count
    let total     = groups * world.instanceCount()
    Console.printf("seeded cluster cut: % instances of % groups, % groups visited, % clusters the CPU draws\n", world.instanceCount(), groups, culling.cut.visited, regions)
    Swag.require(culling.cut.visited >= world.instanceCount() / 2, "the views of the instances in view visit no group")
    Swag.require(culling.cut.visited * 8 < total, "the traversal visits the groups of the hierarchies rather than those the views refine")
}

// A box of six dense faces whose back faces are culled, cut on the GPU from its instance's seeds:
// the normal cones of the clusters of the three faces turned away from the camera leave them out,
// and the frame matches the one whose clusters the CPU cuts and draws one by one, every cluster
// in view drawn.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("cluster cones: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let faces: [6] DocumentFace = [{{1, 0, 0}, {0, 0, 1}, {0, 1, 0}, 0},
                                   {{-1, 0, 0}, {0, 1, 0}, {0, 0, 1}, 0},
                                   {{0, 1, 0}, {1, 0, 0}, {0, 0, 1}, 0},
                                   {{0, -1, 0}, {0, 0, 1}, {1, 0, 0}, 0},
                                   {{0, 0, 1}, {0, 1, 0}, {1, 0, 0}, 0},
                                   {{0, 0, -1}, {1, 0, 0}, {0, 1, 0}, 0}]
    let materials: [1] string = ["{\"pbrMetallicRoughness\": {\"baseColorFactor\": [0.8, 0.6, 0.4, 1], \"metallicFactor\": 0, \"roughnessFactor\": 1}}"]
    let path  = writeFacesDocument(ref files, faces, 32, materials)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world:     RenderWorld
    world.extract(ref scene)

    let camera = OrbitCamera{target: {0, 0, 0}, distance: 5, sceneRadius: 3, yaw: Angle.fromDegrees(35), pitch: Angle.fromDegrees(30)}
    var cpu    = clusterRenderer(gpu, ref scene, directory.toString(), false, 0)
    cpu.settings.meshShaders = false
    let expected = drawClusters(gpu, ref cpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    Swag.require(cpu.meshStreamingStats().drawnRegions > 0, "the CPU draws no cluster: the test shows nothing")

    var onGpu = clusterRenderer(gpu, ref scene, directory.toString(), true, 0)
    onGpu.settings.meshShaders = false
    let image   = drawClusters(gpu, ref onGpu, ref world, camera, target, 4, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
    let culling = ref onGpu.viewState.gpuCulling
    Console.printf("cluster cones: % clusters in view facing away from the camera left out, % drawn by the CPU\n", culling.cut.facingAway, cpu.meshStreamingStats().drawnRegions)
    Swag.require(culling.clusters and culling.seeded, "the instance culling seeds no view of the cut")
    Swag.require(culling.cut.facingAway >= 3, "the clusters of the three faces turned away from the camera are drawn")
    Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the clusters the cones leave out show")
}

// Draws `views` of `world` in batches until the loader of `renderer` holds nothing and no draw
// fades for six frames in a row.
func settleViews(renderer: *Renderer, world: *RenderWorld, views: [..] const RenderView)
{
    var idle = 0_u32
    for 10000
    {
        expect renderer.renderViews(world, views)
        let stats = renderer.meshStreamingStats()
        let quiet = stats.loader.queued == 0 and
                    stats.loader.reading == 0 and
                    stats.loader.waiting == 0 and
                    stats.loader.decoding == 0 and
                    stats.loader.ready == 0 and
                    stats.fading == 0
        idle = quiet ? idle + 1 : 0
        if idle == 6
        {
            return
        }

        Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
    }

    Swag.require(false, "the streamed primitives did not settle")
}

// Two views of a grid of instances drawn in one batch (std.prism.098): the instance culling of
// each view seeds the views of its cut, from the seeds the batch decides once, so the CPU queues
// no view of the cut, and each view draws the pixels the CPU draws for its camera alone.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("seeded multi-view cut: no indirect draws with a count, nothing to compare\n")
        return
    }

    let first  = expect gpu.createTarget({width: 96, height: 96})
    let second = expect gpu.createTarget({width: 96, height: 96})
    defer
    {
        gpu.destroyTarget(second)
        gpu.destroyTarget(first)
    }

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

    let cameras: [2] OrbitCamera = [{target: {0, 0, 0}, distance: 24, sceneRadius: 40, pitch: Angle.fromDegrees(35)},
                                    {target: {6, 0, -6}, distance: 12, sceneRadius: 40, yaw: Angle.fromDegrees(120), pitch: Angle.fromDegrees(50)}]
    let targets:  [2] TargetHandle = [first, second]
    var expected: [2] Pixel.Image
    for camera, index in cameras
    {
        var cpu = clusterRenderer(gpu, ref scene, directory.toString(), false, 1)
        expected[index] = drawClusters(gpu, ref cpu, ref world, camera, targets[index], 4, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
        Swag.require(cpu.meshStreamingStats().drawnRegions > 0, "the CPU draws no cluster: the test shows nothing")
    }

    var onGpu = clusterRenderer(gpu, ref scene, directory.toString(), true, 1)
    let views: [2] RenderView = [{view: onGpu.createView(), camera: cameras[0], target: first, settings: onGpu.settings, background: {0, 0, 0, 1}},
                                 {view: onGpu.createView(), camera: cameras[1], target: second, settings: onGpu.settings, background: {0, 0, 0, 1}}]
    defer
    {
        onGpu.destroyView(views[1].view)
        onGpu.destroyView(views[0].view)
    }

    // The batch draws until a settled run of frames loads and releases no cluster: the demand of
    // the GPU's cut comes back a few frames late.
    var settled = false
    for 100
    {
        let before = onGpu.meshStreamingStats()
        settleViews(ref onGpu, ref world, views)
        settleViews(ref onGpu, ref world, views)
        let after = onGpu.meshStreamingStats()
        if after.loadedRegions == before.loadedRegions and after.releasedRegions == before.releasedRegions
        {
            settled = true
            break
        }
    }

    Swag.require(settled, "the streamed primitives did not settle")
    var visited = 0_u32
    for view, index in views
    {
        let culling = ref (unwrap onGpu.stateOf(view.view)).gpuCulling
        Swag.require(culling.clusters and culling.seeded, "the instance culling of a view seeds no view of the cut")
        Swag.require(culling.cut.constants.viewCount == 0, "the CPU queues views of the cut")
        let image = expect gpu.readTarget(targets[index])
        Swag.require(image.pixels.toSlice() == expected[index].pixels.toSlice(), "a view of the batch draws other clusters than the CPU for its camera")
        visited += culling.cut.visited
    }

    Console.printf("seeded multi-view cut: 2 views of % instances, % groups visited, the same pixels as the CPU for each camera\n", world.instanceCount(), visited)
}
