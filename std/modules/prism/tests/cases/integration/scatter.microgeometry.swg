#global private

using Core, Core.Math

// Waits for the clustered path to draw actual pages while fine detail may still be arriving.
func drawScatteredCut(gpu: IDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)->u64
{
    for 80
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
        if renderer.viewState.gpuCulling.buckets.count > 0 and renderer.meshStreamingStats().residentRegions > 0
        {
            let draws = cameraCutDraws(gpu, renderer)
            if draws.clusters
            {
                return draws.clusters
            }
        }

        Threading.Thread.sleep(8_ms)
    }

    return 0
}

// Draws and retires scattered subpixel triangles through resident cluster pages.
func testScatterMicrogeometry(language: ShaderLanguage)
{
    let device = openTestDevice({validation: true, shaderFallbacks: false, shaderLanguage: language})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount or not gpu.features().primitiveIds
    {
        reportSkippedCase()
        return
    }

    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = writeWavesDocument(ref files, 96, 0.1, embedded: true)
    let scene = expect Scene.load(path, {deferMeshBuffers: true})
    let receiver:   [1] Scatter.Triangle  = [{{-2, 0, -2}, {-2, 0, 2}, {2, 0, -2}}]
    let prototypes: [1] Scatter.Prototype = [{mesh: 0, minScale: 0.27, maxScale: 0.34}]
    let placed = expect Scatter.cellPlacements(ref scene, receiver, prototypes, {density: 3, seed: 51}, gpu)
    Swag.require(placed.count == 24)
    let cell = WorldCell{0, 0}
    let cells: [1] WorldPack.Cell = [{cell, placed.toSlice()}]
    let glb = expect File.readAllBytes(path)
    let packPath = Path.combine(directory, "scatter.swagpack")
    expect WorldPack.write(packPath.toString(), glb.toSlice(), cells)
    let pack = expect WorldPack.open(packPath.toString())
    var empty: Scene
    var world: RenderWorld
    world.extract(ref empty)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {directory: directory, racyWindow: 0}})
    renderer.settings.gpuCulling           = true
    renderer.settings.visibilityBuffer     = true
    renderer.settings.shadows.enabled      = false
    renderer.settings.softwareRaster       = true
    renderer.settings.environmentIntensity = 0
    renderer.settings.headlight            = 2
    renderer.settings.samples              = 1
    expect renderer.upload(ref empty)
    renderer.setMeshUploadBudget(128 * 1024)
    renderer.setMeshLevelError(0)
    renderer.setMeshLevelFade(0)
    renderer.viewState.gpuCulling.cut.cameraGates = false
    var stream = expect WorldStreaming.create(ref renderer, ref world)
    let mount = expect stream.mountPack(ref pack)
    var placements = expect pack.loadCell(cell, mount.firstMesh)
    expect stream.prefetchCell(cell, #move placements)
    Swag.require(stream.setVisible(cell.id(), true))

    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {-0.3, 0, -0.3}, distance: 3.8, sceneRadius: 4, pitch: Angle.fromDegrees(75)}
    let draws  = drawScatteredCut(gpu, ref renderer, ref world, camera, target)
    Swag.require(draws > 0 and renderer.viewState.gpuCulling.clusters and world.instanceCount() == 24)
    let stats     = renderer.meshStreamingStats()
    let mesh      = ref (unwrap renderer.meshStreaming).meshes[0]
    var uploading = 0_u32
    for cluster in mesh.clusters.clusters where cluster.uploadSequence
    {
        uploading += 1
    }

    Console.printf("scatter clusters: % resident, % drawn, % uploads awaiting publication\n", stats.residentRegions, draws, uploading)
    Swag.require(livePasses(ref renderer, "visibility") == 1)
    let image   = expect gpu.readTarget(target)
    var covered = 0_u64
    for y in cast(s32, image.height)
    {
        for x in cast(s32, image.width)
        {
            if image.pixelColor(x, y).r > 12
            {
                covered += 1
            }
        }
    }

    Swag.require(covered > 400)
    Swag.require(stream.remove(cell.id()) and world.instanceCount() == 0)
    Swag.require(renderer.meshStreamingStats().residentRegions == 0)
    for cluster in mesh.clusters.clusters
    {
        Swag.require(not cluster.uploadSequence and not cluster.request.isValid())
    }

    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool =>
                  r.meshStreamingStats().residentRegions == 0)
    let retired = renderer.meshStreamingStats()
    Swag.require(retired.loadedRegions == stats.loadedRegions and retired.pendingRegions == 0)
    var reloaded = expect pack.loadCell(cell, mount.firstMesh)
    expect stream.prefetchCell(cell, #move reloaded)
    Swag.require(stream.setVisible(cell.id(), true))
    Swag.require(drawScatteredCut(gpu, ref renderer, ref world, camera, target) > 0)
    Swag.require(renderer.meshStreamingStats().loadedRegions > stats.loadedRegions)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    testScatterMicrogeometry(.Glsl)
}

// The software Vulkan driver compiles the Swag visibility renderer on first use.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    testScatterMicrogeometry(.Swag)
}
