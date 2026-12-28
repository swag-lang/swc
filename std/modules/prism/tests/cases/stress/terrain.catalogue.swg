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
        expect scene.writeTerrain(path, catalogueOrigin(i), CatalogueLevel, func||(_, _) fail => TerrainSample{})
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

// Run the same packs as immediate and interleaved mounts. Revisit the beginning
// and distinguish permanent catalogue records from the one-root geometry window.
#[Swag.TestTag("stress")]
#test
{
    var files = documentFiles()
    let scene = Scene{}
    let paths = cookCatalogueRoute(ref files, ref scene)
    measureTerrainCatalogueRoute(ref scene, paths.toSlice(), false)
    measureTerrainCatalogueRoute(ref scene, paths.toSlice(), true)
}
