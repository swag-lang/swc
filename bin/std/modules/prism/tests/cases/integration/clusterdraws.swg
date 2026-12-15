#global private

using Core, Core.Math

// Returns a renderer of the uploaded `scene` that streams its meshes from the packs it cooks into
// `directory`, culls on the GPU when `gpuCulling` is set, and draws without the screen-space
// passes or shadows, with a linear output.
func clusterRenderer(gpu: IDevice, scene: *const Scene, directory: string, gpuCulling: bool, levelError: f32)->Renderer
{
    var result = expect Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
    result.settings.toneMapper          = .Clamp
    result.settings.screenSpace.enabled = false
    result.settings.solarSky.enabled    = false
    result.settings.shadows.enabled     = false
    result.settings.gpuCulling          = gpuCulling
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
