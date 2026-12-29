#global private

using Core, Core.Math

const RouteRegions = 6_u32
const RootLevel = 1_u8
const CellSize = 32_u32
func routeCell(index: u32)->WorldCell => {cast(s32, index << RootLevel), 0}
func routeMaterial(index: u32)->u32 => (index / 2 + index) % 2

// Hold the publication that withdraws the old proxy after the raster tile has left.
func holdTerrainRetirement(renderer: *Renderer, terrain: *TerrainStreaming, device: *VulkanDevice, path: string)
{
    renderer.finishFrames()
    device.drainStreamTransfers()
    Swag.require(not renderer.rayScene.pendingUpload)
    let previous = routeCell(0)
    let tree = unwrap terrain.trees.tryFind(previous.id())
    let mesh = tree.value.firstMesh
    let primitive = renderer.meshFirst[mesh]
    let stream = renderer.streamedPrimitivesOf(mesh)[0]
    let entry = ref renderer.meshStreaming!.meshes[stream]
    let oldFile = entry.file
    let revision = renderer.rayScene.revision

    var gate = Sync.Event.create()
    var worker: Swag.Work
    Gpu.Diagnostics.submitTransferWork(device, ref worker, func|ref gate|() { gate.wait() })
    defer
    {
        gate.signal()
        worker.wait()
        device.drainStreamTransfers()
    }

    discard expect terrain.update(routeCell(1), 0.1)
    Swag.require(not terrain.active.contains(previous.id()) and entry.stage == .Dormant)
    Swag.require(not expect renderer.rayScene.update(device, asyncTransfer: true))
    let transfer = renderer.rayScene.proxyTransfer
    Swag.require(renderer.rayScene.pendingUpload and transfer and not device.streamDone(transfer))

    var replacement = expect TerrainRegion.open(path, CellSize)
    Swag.require(not (expect terrain.replaceRegion(previous, ref replacement)))
    Swag.require(terrain.trees.contains(previous.id()) and replacement.cellOrigin() == routeCell(2))
    Swag.require(entry.file == oldFile and renderer.primitives[primitive].material == routeMaterial(0))
    let traced = renderer.rayScene.stats()
    Swag.require(renderer.rayScene.revision == revision and traced.proxies == 1 and traced.bytes != 0)
    Console.printf("held terrain proxy: % triangles, % published geometry bytes, % retiring device bytes\n",
                   traced.triangles, traced.bytes, device.stats().retiringBytes)
}

struct TerrainFrameReader
{
    reading: Sync.Event
    resume:  Sync.Event
}

impl IRenderOverlay for TerrainFrameReader
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, _: *OverlayGraph) fail
    {
        .reading.signal()
        discard try .resume.waitFor(2_s)
    }

    mtd impl release(_: IDevice) {}
}

// A slot replacement is a poll even while an earlier CPU frame is still preparing its draws.
func checkTerrainFrameReader(renderer: *Renderer, terrain: *TerrainStreaming, world: *RenderWorld, target: TargetHandle,
                             camera: OrbitCamera, previous: WorldCell, region: *TerrainRegion)
{
    var overlay = TerrainFrameReader{reading: Sync.Event.create(), resume: Sync.Event.create()}
    let overlays: [1] IRenderOverlay = [ref overlay]
    defer
    {
        overlay.resume.signal()
        renderer.finishFrames()
    }

    expect renderer.renderPrepared(world, func||(_: Threading.TaskJob) fail {},
                                   {camera: camera, target: target, settings: renderer.settings, overlays: overlays},
                                   func||(failure: maybe any) { Swag.require(not failure, Errors.message(failure)) })
    Swag.require(expect overlay.reading.waitFor(30_s))
    var timer: Time.Stopwatch
    timer.start()
    let replaced = expect terrain.replaceRegion(previous, region)
    let elapsed = timer.elapsedMicroseconds()
    Swag.require(renderer.hasFrameInFlight() and not replaced and terrain.trees.contains(previous.id()),
                 Format.toString("terrain replacement joined a held CPU frame after % us", elapsed))
    Console.printf("held CPU frame: terrain slot poll returned in % us\n", elapsed)
}

// Keeps a terrain route in two slots through real raster and traced-scene streaming.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var scene = texturedSquares(2, {})
    scene.roots.clear()
    scene.meshes.clear()
    scene.nodes.clear()
    for color in [Pixel.Color.fromRgb(255, 0, 0), Pixel.Color.fromRgb(0, 255, 0)]
    {
        var image = Pixel.Image.create(4, 4, .RGBA8)
        image.fill(color)
        scene.images.add(#move image)
    }

    var files = documentFiles()
    var paths: Array!{String}
    for index in RouteRegions
    {
        let path = Path.combine(files.directory, Format.toString("route-%.terrain", index))
        files.names.add(Path.fileName(path.toString()) orelse "")
        expect scene.writeTerrain(path.toString(), routeCell(index), RootLevel,
                                  func|index|(_, _) fail => TerrainSample{height: cast(f32, index) / 8},
                                  {cellSize: CellSize, quads: 2, material: routeMaterial(index)})
        paths.add(#move path)
    }

    let device = openTestDevice({validation: true})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target = expect gpu.createTarget({width: 48, height: 48})
    defer gpu.destroyTarget(target)
    var executor: Swag.Executor
    executor.start("Terrain frame reader")
    defer executor.close()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.settings.solarSky.enabled = false
    renderer.settings.shadows.enabled = false
    renderer.settings.toneMapper = .Clamp
    var traced = renderer.settings
    traced.emissiveLights = device.features().rayQuery
    expect renderer.upload(ref scene, [traced])
    var world: RenderWorld
    world.extract(ref scene)
    let camera = OrbitCamera{target: {32, 0, 32}, distance: 45, pitch: Angle.fromDegrees(75), sceneRadius: 80}
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {}, CellSize, RootLevel, {regionRadius: 0, maxTiles: 1})
    for index in 2
    {
        var region = expect TerrainRegion.open(paths[index].toString(), CellSize)
        expect terrain.mount(ref region)
    }

    terrain.sealCatalog()
    var slots: [2] WorldCell = [routeCell(0), routeCell(1)]
    let records = 2 * terrainTileCount(RootLevel)
    var previous: InstanceHandle
    var peakMesh, peakImage, peakRetiring, peakProxy = 0_u64
    for step in RouteRegions * 2
    {
        let index = cast(u32, step % RouteRegions)
        let slot = step % 2
        let origin = routeCell(index)
        if slots[slot] != origin
        {
            var next = expect TerrainRegion.open(paths[index].toString(), CellSize)
            let current = slots[(slot + 1) % 2]
            let evicted = slots[slot]
            if step == 2
            {
                renderer.deviceThread = ref executor
                defer renderer.deviceThread = null
                checkTerrainFrameReader(ref renderer, ref terrain, ref world, target, camera, evicted, ref next)
            }

            Threading.waitUntil("the old native terrain slot can be reused",
                func|terrain = ref terrain, renderer = ref renderer, world = ref world, next = ref next, camera = ref camera, target, evicted, current|()->bool
            {
                if expect terrain.replaceRegion(evicted, next)
                {
                    return true
                }

                Swag.require(terrain.hasCoverage(current, RootLevel))
                expect renderer.render(world, deref camera, target, {})
                return false
            })
            slots[slot] = origin
            Swag.require(not terrain.hasCoverage(evicted, RootLevel))
        }

        expect terrain.setGridOrigin(origin)
        Threading.waitUntil("the root and its traced proxy are drawable",
            func|terrain = ref terrain, renderer = ref renderer, world = ref world, origin, camera = ref camera, target|()->bool
        {
            discard expect terrain.update(origin, 0.1)
            expect renderer.render(world, deref camera, target, {})
            if not terrain.hasCoverage(origin, RootLevel)
            {
                return false
            }

            let tree = unwrap terrain.trees.tryFind(origin.id())
            let primitive = renderer.meshFirst[tree.value.firstMesh]
            return not renderer.rayScene.uploaded or
                   (not renderer.rayScene.pendingUpload and renderer.rayScene.spans[primitive].streamed)
        })
        let tree = unwrap terrain.trees.tryFind(origin.id())
        let resident = (unwrap terrain.cells.cells.tryFind(tree.value.first)).value.instances[0]
        Swag.require(world.contains(resident) and not world.contains(previous))
        previous = resident
        let image = expect Prism.readTarget(gpu, target)
        let pixel = image.pixelColor(24, 24)
        if routeMaterial(index) == 0
        {
            Swag.require(pixel.r > 192 and pixel.g < 32, Format.toString("tile % should be red, got %", index, pixel))
        }
        else
        {
            Swag.require(pixel.g > 192 and pixel.r < 32, Format.toString("tile % should be green, got %", index, pixel))
        }

        Swag.require(world.instanceCount() == 1 and renderer.primitives.count == records and terrain.trees.count == 2)
        Swag.require(renderer.meshStreaming!.meshes.count == records and world.meshBoxes.count == records)
        let primitive = renderer.meshFirst[tree.value.firstMesh]
        Swag.require(renderer.primitives[primitive].material == routeMaterial(index))
        const HeightOffset = #offsetof(Vertex.position) + #sizeof(f32)
        let height = readFloats(gpu, renderer.primitives[primitive].vertices, HeightOffset, 1)
        Swag.require(height[0] == cast(f32, index) / 8)
        if renderer.rayScene.uploaded
        {
            Swag.require(renderer.rayScene.primitives[primitive].material == routeMaterial(index))
            Swag.require(renderer.rayScene.stats().proxies <= 2)
        }

        let report = renderer.memoryReport()
        peakMesh = Math.max(peakMesh, report.meshResident)
        peakImage = Math.max(peakImage, report.imageResident)
        peakRetiring = Math.max(peakRetiring, device.stats().retiringBytes)
        peakProxy = Math.max(peakProxy, renderer.rayScene.stats().bytes)
        if step == 0 and renderer.rayScene.uploaded
        {
            holdTerrainRetirement(ref renderer, ref terrain, device, paths[2].toString())
        }
    }

    terrain.clear()
    Threading.waitUntil("the cleared terrain retires its last native proxy", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.rayScene.stats().proxies == 0 and not renderer.rayScene.pendingUpload
    })
    let cleared = renderer.memoryReport()
    Swag.require(world.instanceCount() == 0 and terrain.trees.count == 2 and cleared.meshResident == 0)
    Swag.require(cleared.imageResident == peakImage)
    let meshes = unwrap renderer.meshStreaming
    for ref mesh in meshes.meshes
    {
        Swag.require(mesh.terrainFile.hasValue() and mesh.terrainFile.ownerCount() == 1)
    }

    Console.printf("two terrain laps: records=%, mesh bytes=%, image bytes=%, retiring device bytes=%, traced bytes=%\n",
                   records, peakMesh, peakImage, peakRetiring, peakProxy)
    Swag.require(device.stats().validationMessages == 0)
}
