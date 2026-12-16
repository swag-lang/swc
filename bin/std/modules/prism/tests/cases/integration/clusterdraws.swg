#global private

using Core, Core.Math

// Returns a renderer of the uploaded `scene` that streams its meshes from the packs it cooks into
// `directory`, culls on the GPU when `gpuCulling` is set, draws its opaque surfaces through the
// visibility buffer when `visibility` is set, and draws without the screen-space passes or
// shadows, with a linear output.
func clusterRenderer(gpu: IDevice, scene: *const Scene, directory: string, gpuCulling: bool, levelError: f32, visibility = false)->Renderer
{
    var result = expect Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
    result.settings.toneMapper          = .Clamp
    result.settings.screenSpace.enabled = false
    result.settings.solarSky.enabled    = false
    result.settings.shadows.enabled     = false
    result.settings.gpuCulling          = gpuCulling
    result.settings.visibilityBuffer    = visibility
    result.settings.samples             = visibility ? 1 : result.settings.samples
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
                result.pixels += 1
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
        let shaded  = drawClusters(gpu, ref forward, ref world, camera, target, 4, gpuCut)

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
                       index, againstCpu.pixels, againstCpu.largest, againstForward.pixels, againstForward.largest)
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
                       index, computed, cut.buckets.count, againstHardware.pixels, againstHardware.largest)
        Swag.require(cut.clusters and computed > 0 and computed == cut.buckets.count)
        Swag.require(livePasses(ref software, "visibility raster") == 1 and livePasses(ref software, "visibility merge") == 1)
        Swag.require(againstHardware.pixels == 0)
    }
}
