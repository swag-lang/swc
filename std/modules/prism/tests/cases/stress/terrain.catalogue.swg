#global private

using Core, Core.Math

func drawCatalogueRoot(renderer: *Renderer, terrain: *TerrainStreaming, world: *RenderWorld, origin: WorldCell, target: TargetHandle)
{
    expect terrain.setGridOrigin(origin)
    let camera = OrbitCamera{target: {256, 0, 256}, distance: 500, pitch: Angle.fromDegrees(75), sceneRadius: 1024}
    Threading.waitUntil("the only active catalogue root loads", func|renderer, terrain, world, origin, target, camera = ref camera|()->bool
    {
        let cut = expect terrain.update(origin, 0.1)
        expect renderer.render(world, deref camera, target, {})
        Swag.require(cut.requested <= 1)
        return terrain.hasCoverage(origin, 4)
    })
}

func requireCatalogueVertex(device: *const RecordingDevice, handle: BufferHandle, height: f32)
{
    let bytes = device.contents[handle.id - 1].toSlice()
    Swag.require(bytes.count >= #sizeof(Vertex))
    let vertices = cast([*] const Vertex, bytes.buffer)
    Swag.require(vertices[0].position.y == height)
}

const CatalogueRegions = 32_u32
const CatalogueLevel   = 4_u8

func catalogueOrigin(index: u32)->WorldCell => {cast(s32, index << CatalogueLevel), 0}

func cookCatalogueRoute(files: *DocumentFiles, scene: *const Scene)->Array!{String}
{
    var paths: #returntype
    for i in CatalogueRegions
    {
        let name = Format.toString("catalogue-%.terrain", i)
        files.names.add(name)
        let path = Path.combine(files.directory, name)
        expect scene.writeTerrain(path, catalogueOrigin(i), CatalogueLevel, func|i|(_, _) fail => TerrainSample{height: cast(f32, i)},
                                  {material: i % 2})
        paths.add(#move path)
    }

    return paths
}

func measureTerrainCatalogueRoute(scene: *const Scene, paths: [..] const String, interleaved: bool)
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {0, 0}, 32, CatalogueLevel, {regionRadius: 0, maxTiles: 1})
    var peakGeometry:     u64
    var totalMountMicros: u64
    var errorBytes:       u64
    var mappingBytes:     u64

    for pair in CatalogueRegions / 2
    {
        let first = cast(u32, pair) * 2
        var regions: [2] TerrainRegion = [expect TerrainRegion.open(paths[first], 32),
                                         expect TerrainRegion.open(paths[first + 1], 32)]
        if interleaved
        {
            for ref region in regions
            {
                var watch: Time.Stopwatch
                watch.start()
                Swag.require(not (expect terrain.mountStep(region, {maxPrimitives: 32})))
                totalMountMicros += watch.elapsedMicroseconds()
                Swag.require(not terrain.hasCoverage(region.cellOrigin(), CatalogueLevel))
            }
        }

        for ref region, offset in regions
        {
            var watch: Time.Stopwatch
            watch.start()
            expect terrain.mount(region)
            totalMountMicros += watch.elapsedMicroseconds()
            let origin = catalogueOrigin(first + cast(u32, offset))
            let tree = unwrap terrain.trees.tryFind(origin.id())
            errorBytes   += tree.value.errors.count * #sizeof(TerrainTileError)
            mappingBytes += tree.value.meshes.count * #sizeof(u32)
            Swag.require(tree.value.meshes.count == (interleaved ? terrainTileCount(CatalogueLevel) : 0))
            drawCatalogueRoot(ref renderer, ref terrain, ref world, origin, target)
            peakGeometry = Math.max(peakGeometry, renderer.meshStreamingStats().residentBytes)
        }
    }

    drawCatalogueRoot(ref renderer, ref terrain, ref world, catalogueOrigin(0), target)
    let streamed = renderer.meshStreaming!.meshes.count
    Console.printf("catalogue interleaved=% regions=% primitive_bytes=% descriptor_bytes=% error_bytes=% mapping_bytes=% mount_usec=% peak_geometry_bytes=%\n",
                   interleaved, terrain.trees.count, renderer.primitives.count * #sizeof(GpuPrimitive), streamed * #sizeof(StreamedMesh),
                   errorBytes, mappingBytes, totalMountMicros, peakGeometry)

    terrain.clear()
    Swag.require(terrain.trees.count == CatalogueRegions and renderer.meshStreamingStats().residentBytes == 0)
    renderer.release()
    Swag.require(renderer.primitives.isEmpty())
}

// Keep two private catalogue slots while crossing the same route twice. A
// replacement may only claim the previous region's slots after its root leaves.
func measureReusedCatalogueRoute(scene: *const Scene, paths: [..] const String)
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {}, 32, CatalogueLevel, {regionRadius: 0, maxTiles: 1})
    for i in 2
    {
        var region = expect TerrainRegion.open(paths[i], 32)
        expect terrain.mount(ref region)
    }

    terrain.sealCatalog()
    let indexCapacity = terrain.trees.capacity
    var slots: [2] WorldCell = [catalogueOrigin(0), catalogueOrigin(1)]
    let records = 2 * terrainTileCount(CatalogueLevel)
    var peakGeometry: u64
    drawCatalogueRoot(ref renderer, ref terrain, ref world, slots[0], target)
    let first = (unwrap terrain.cells.cells.tryFind((unwrap terrain.trees.tryFind(slots[0].id())).value.first)).value.instances[0]
    var blocked = expect TerrainRegion.open(paths[2], 32)
    requireError(try terrain.mount(ref blocked), Errors.BadParameterError)
    requireError(try terrain.reserveTiles(1), Errors.BadParameterError)
    Swag.require(renderer.primitives.count == records and terrain.trees.count == 2)
    Swag.require(not (expect terrain.replaceRegion(slots[0], ref blocked)))

    for index in 1 until CatalogueRegions * 2
    {
        let slot = index % 2
        let destination = catalogueOrigin(cast(u32, index % CatalogueRegions))
        if slots[slot] != destination
        {
            var next = expect TerrainRegion.open(paths[index % CatalogueRegions], 32)
            let previous = slots[slot]
            if index == 2
            {
                let pending = expect terrain.update(previous, 0.1)
                Swag.require(pending.newRequests == 1 and not terrain.hasCoverage(previous, CatalogueLevel))
                discard expect terrain.update(slots[1], 0.1)

                device.holdQueues = true
                let commands = CommandList{}
                let lists: [1] *const CommandList = [ref commands]
                let draw = expect gpu.submit({queue: .Compute, lists: lists})
                renderer.frames.track(draw)
                Swag.require(not (expect terrain.replaceRegion(previous, ref next)))
                expect gpu.wait(draw)
                device.holdQueues = false
            }

            let camera = OrbitCamera{target: {256, 0, 256}, distance: 500, pitch: Angle.fromDegrees(75), sceneRadius: 1024}
            Threading.waitUntil("the previous terrain catalogue slot retires",
                        func|renderer = ref renderer, terrain = ref terrain, world = ref world, next = ref next, previous, camera = ref camera, target|()->bool
            {
                if expect terrain.replaceRegion(previous, next)
                {
                    return true
                }

                expect renderer.render(world, deref camera, target, {})
                return false
            })
            slots[slot] = destination
            Swag.require(not terrain.hasCoverage(previous, CatalogueLevel))
        }

        drawCatalogueRoot(ref renderer, ref terrain, ref world, destination, target)
        Swag.require(not world.contains(first))
        Swag.require(world.instanceCount() == 1 and renderer.primitives.count == records and terrain.trees.count == 2)
        Swag.require(renderer.meshStreaming!.meshes.count == records and world.meshBoxes.count == records)
        Swag.require(terrain.trees.capacity == indexCapacity)
        let entry = unwrap terrain.trees.tryFind(destination.id())
        let stream = renderer.streamedPrimitivesOf(entry.value.firstMesh)[0]
        let tile = ref renderer.meshStreaming.meshes[stream]
        let file = unwrap tile.file
        Swag.require(file.ranges[0].path == paths[index % CatalogueRegions] and file.bounds.max.y == cast(f32, index % CatalogueRegions))
        Swag.require(renderer.primitives[tile.primitive].material == (index % CatalogueRegions) % 2)
        requireCatalogueVertex(ref device, renderer.primitives[tile.primitive].vertices, cast(f32, index % CatalogueRegions))
        peakGeometry = Math.max(peakGeometry, renderer.meshStreamingStats().residentBytes)
    }

    Console.printf("catalogue reused_regions=% primitive_bytes=% descriptor_bytes=% peak_geometry_bytes=%\n",
                   slots.count, records * #sizeof(GpuPrimitive), records * #sizeof(StreamedMesh), peakGeometry)
    terrain.clear()
    Swag.require(renderer.meshStreamingStats().residentBytes == 0)
    renderer.release()
}

// Run the same packs as immediate and interleaved mounts. Revisit the beginning
// and distinguish permanent catalogue records from the one-root geometry window.
#[Swag.TestTag("stress")]
#test
{
    var files = documentFiles()
    var scene: Scene
    scene.materials.add(Material{baseColor: {0.35, 0.40, 0.22, 1}})
    scene.materials.add(Material{baseColor: {0.40, 0.32, 0.20, 1}})
    let paths = cookCatalogueRoute(ref files, ref scene)
    measureTerrainCatalogueRoute(ref scene, paths.toSlice(), false)
    measureTerrainCatalogueRoute(ref scene, paths.toSlice(), true)
    measureReusedCatalogueRoute(ref scene, paths.toSlice())
}


const LongCatalogueLevel = 1_u8
const LongCatalogueCell  = 4_u32

func longCatalogueOrigin(index: u32)->WorldCell => {(cast(s32, index) - 500) * 2, 0}

func requireCatalogueLap(renderer: *Renderer, terrain: *TerrainStreaming, regions, lap: u32, sealed: bool)
{
    let retained = sealed ? 2 : regions
    let records = retained * terrainTileCount(LongCatalogueLevel)
    let streaming = unwrap renderer.meshStreaming
    Swag.require(terrain.trees.count == retained and renderer.primitives.count == records and streaming.meshes.count == records)
    let world = unwrap terrain.cells.world
    Swag.require(world.meshBoxes.count == records and world.primitiveBoxes.count == records)
    var errors, mappings, files, fileOwners: u64
    for _, tree in terrain.trees
    {
        errors   += tree.errors.count * #sizeof(TerrainTileError)
        mappings += tree.meshes.count * #sizeof(u32)
    }

    for ref mesh in streaming.meshes
    {
        files += cast(u64, mesh.terrainFile.hasValue())
        fileOwners += mesh.terrainFile.ownerCount()
    }

    Swag.require(errors == records * #sizeof(TerrainTileError) and mappings == 0)
    Swag.require(files == records and fileOwners == files)
    Swag.require(streaming.owners.count == 0 and streaming.ready.isEmpty())
    let recordBytes = records * (#sizeof(GpuPrimitive) + #sizeof(StreamedMesh))
    Console.printf("catalogue long regions=% sealed=% lap=% records=% record_bytes=% error_bytes=% mapping_bytes=% files=% file_owners=% decode_owners=% resident_bytes=%\n",
                   regions, sealed, lap, records, recordBytes, errors, mappings, files, fileOwners,
                   streaming.owners.count, renderer.meshStreamingStats().residentBytes)
}

func runLongCatalogueRoute(scene: *const Scene, paths: [..] const String, sealed: bool)
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {}, LongCatalogueCell, LongCatalogueLevel,
                                                  {regionRadius: 0, maxTiles: 1})
    let count = cast(u32, paths.count)
    var slots: [2] WorldCell = [longCatalogueOrigin(0), longCatalogueOrigin(1)]
    if sealed
    {
        for slot in 2
        {
            var region = expect TerrainRegion.open(paths[slot], LongCatalogueCell)
            expect terrain.mount(ref region)
        }
        terrain.sealCatalog()
    }

    let capacity = terrain.trees.capacity
    var last: InstanceHandle
    var firstReader: Shared!{PrimitiveFile}
    for lap in 3_u32
    {
        for index in count
        {
            let origin = longCatalogueOrigin(index)
            let slot   = index % 2
            if sealed and slots[slot] != origin
            {
                let previous = slots[slot]
                let previousId = (unwrap terrain.trees.tryFind(previous.id())).value.first
                var region = expect TerrainRegion.open(paths[index], LongCatalogueCell)
                Threading.waitUntil("the old catalogue root releases its slot", func|renderer = ref renderer, terrain = ref terrain,
                                    previous, region = ref region|()->bool
                {
                    if expect terrain.replaceRegion(previous, region)
                    {
                        return true
                    }

                    discard expect renderer.serviceStreaming()
                    return false
                })
                slots[slot] = origin
                Swag.require(terrain.trees.capacity == capacity and not terrain.trees.contains(previous.id()))
                Swag.require(not terrain.cells.cells.contains(previousId))
                Swag.require(previousId != (unwrap terrain.trees.tryFind(origin.id())).value.first)
            }
            else if not sealed and lap == 0
            {
                var region = expect TerrainRegion.open(paths[index], LongCatalogueCell)
                expect terrain.mount(ref region)
            }

            Threading.waitUntil("the current root is drawable", func|renderer = ref renderer, terrain = ref terrain, origin|()->bool
            {
                let cut = expect terrain.update(origin, 0.1)
                discard expect renderer.serviceStreaming()
                Swag.require(cut.requested <= 1)
                return terrain.hasCoverage(origin, LongCatalogueLevel)
            })
            Swag.require(not world.contains(last))

            let tree = unwrap terrain.trees.tryFind(origin.id())
            let root = unwrap terrain.cells.cells.tryFind(tree.value.first)
            let stream = renderer.streamedPrimitivesOf(tree.value.firstMesh)[0]
            let tile = ref (unwrap renderer.meshStreaming).meshes[stream]
            let file = unwrap tile.file
            Swag.require(world.instanceCount() == 1 and tile.whole)
            Swag.require(file.ranges[0].path == paths[index] and file.bounds.max.y == cast(f32, index))
            Swag.require(renderer.primitives[tile.primitive].material == index % 2)
            requireCatalogueVertex(ref device, renderer.primitives[tile.primitive].vertices, cast(f32, index))
            last = root.value.instances[0]
            if sealed and lap == 0 and index == 0
            {
                firstReader = tile.terrainFile
            }
            else if sealed and lap == 0 and index == 2
            {
                let held = unwrap firstReader.get()
                Swag.require(firstReader.ownerCount() == 1 and held.ranges[0].path == paths[0] and held.bounds.max.y == 0)
                firstReader = {}
            }
        }

        Threading.waitUntil("catalogue loads have retired", func|renderer = ref renderer|()->bool
        {
            discard expect renderer.serviceStreaming()
            return renderer.isStreamingSettled()
        })
        requireCatalogueLap(ref renderer, ref terrain, count, lap + 1, sealed)
    }

    terrain.clear()
    Swag.require(renderer.meshStreamingStats().residentBytes == 0 and world.instanceCount() == 0)
}

// Compare append-only and sealed catalogues at fixed live coverage over three laps.
#[Swag.TestTag("stress")]
#test
{
    var files = documentFiles()
    var scene: Scene
    scene.materials.add(Material{baseColor: {0.35, 0.40, 0.22, 1}})
    scene.materials.add(Material{baseColor: {0.40, 0.32, 0.20, 1}})
    var paths: Array!{String}
    for i in 1000_u32
    {
        let name = Format.toString("long-catalogue-%.terrain", i)
        files.names.add(name)
        let path = Path.combine(files.directory, name)
        expect scene.writeTerrain(path, longCatalogueOrigin(i), LongCatalogueLevel,
                                  func|i|(_, _) fail => TerrainSample{height: cast(f32, i)},
                                  {cellSize: LongCatalogueCell, quads: 2, material: i % 2})
        paths.add(#move path)
    }

    for count in [128, 1000]
    {
        let route = paths.toSlice()[until count]
        runLongCatalogueRoute(ref scene, route, false)
        runLongCatalogueRoute(ref scene, route, true)
    }
}
