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
