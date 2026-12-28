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

func measureTerrainCatalogueRoute(files: *DocumentFiles, scene: *const Scene, renderer: *Renderer, world: *RenderWorld, target: TargetHandle)
{
    var terrain = expect TerrainStreaming.create(renderer, world, {0, 0}, 32, 4, {regionRadius: 0, maxTiles: 1})
    var peakGeometry:     u64
    var totalMountMicros: u64
    var errorBytes:       u64

    for i in 32_u32
    {
        let origin = WorldCell{cast(s32, i * 16), 0}
        let name   = Format.toString("catalogue-%.terrain", i)
        files.names.add(name)
        let path = Path.combine(files.directory, name)
        expect scene.writeTerrain(path, origin, 4, func||(_, _) fail => TerrainSample{})
        var region = expect TerrainRegion.open(path, 32)
        var watch: Time.Stopwatch
        watch.start()
        expect terrain.mount(ref region)
        totalMountMicros += watch.elapsedMicroseconds()
        let tree = unwrap terrain.trees.tryFind(origin.id())
        errorBytes += tree.value.errors.count * #sizeof(TerrainTileError)
        Swag.require(tree.value.meshes.isEmpty())
        drawCatalogueRoot(renderer, ref terrain, world, origin, target)
        peakGeometry = Math.max(peakGeometry, renderer.meshStreamingStats().residentBytes)

        if i == 0 or i == 7 or i == 15 or i == 31
        {
            let streamed = renderer.meshStreaming!.meshes.count
            Console.printf("regions=% primitives=% primitive_bytes=% descriptors=% descriptor_bytes=% error_bytes=% mount_usec=% resident_geometry_bytes=%\n",
                           i + 1,
                           renderer.primitives.count,
                           renderer.primitives.count * #sizeof(GpuPrimitive),
                           streamed,
                           streamed * #sizeof(StreamedMesh),
                           errorBytes,
                           totalMountMicros,
                           renderer.meshStreamingStats().residentBytes)
        }
    }

    drawCatalogueRoot(renderer, ref terrain, world, {0, 0}, target)
    Console.printf("after_revisit regions=% primitives=% peak_resident_geometry_bytes=%\n", terrain.trees.count, renderer.primitives.count, peakGeometry)
    terrain.clear()
    Console.printf("after_clear regions=% primitives=% resident_geometry_bytes=%\n",
                   terrain.trees.count,
                   renderer.primitives.count,
                   renderer.meshStreamingStats().residentBytes)
    Swag.require(renderer.meshStreamingStats().residentBytes == 0)
}

// A one-way route keeps one root drawable. Revisit the beginning and account for
// the catalogue separately from the geometry that remained active along the route.
#[Swag.TestTag("stress")]
#test
{
    var files           = documentFiles()
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    var scene:  Scene
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)

    measureTerrainCatalogueRoute(ref files, ref scene, ref renderer, ref world, target)
    renderer.release()
    Swag.require(renderer.primitives.isEmpty())
}
