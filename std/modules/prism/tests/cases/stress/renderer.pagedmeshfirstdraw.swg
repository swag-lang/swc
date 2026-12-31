#global #[Swag.StrictSafety]
#global private

using Core

// Measure a cold paged mesh up to the first rendered frame that contains its geometry.
#[Swag.TestTag("stress")]
#test
{
    var files     = documentFiles()
    let path      = writeWavesDocument(ref files, 200, 0.025)
    let scene     = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let device = expect Prism.openCpuDevice({checkShaders: testShaderChecks()})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    renderer.settings.shadows.enabled = false
    renderer.setMeshLevelFade(0)
    renderer.setMeshLevelError(100)

    var watch: Time.Stopwatch
    watch.start()
    expect renderer.upload(ref scene)
    let streaming = unwrap renderer.meshStreaming
    Swag.require(streaming.meshes.count == 1 and streaming.meshes[0].cook.paged)
    for
    {
        // The guard of [[Core.Threading.waitUntil]] against a draw that never comes.
        Swag.require(watch.elapsedMilliseconds() < 600_000, "the cold paged mesh did not draw")
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let stats = renderer.meshStreamingStats()
        if stats.drawnTriangles
        {
            let elapsed = watch.elapsedMicroseconds()
            let image   = expect Prism.readTarget(gpu, target)
            let store   = unwrap renderer.cookCache
            store.waitPublications()
            let cache = store.stats()
            Swag.require(cache.misses > 0 and cache.published > 0)
            Console.printf("first paged draw in % us, % triangles, frame hash %\n", elapsed, stats.drawnTriangles, Hash.xxHash64(image.pixels.toSlice()))
            return
        }

        Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
    }
}

// Isolate cut preparation and delivery from rendering and pack I/O.
#[Swag.TestTag("stress.pagedmesh.delivery")]
#test
{
    var files   = documentFiles()
    let path    = writeWavesDocument(ref files, 200, 0.025)
    let scene   = expect Scene.load(path.toString())
    let shape   = ref scene.meshes[0].primitives[0]
    let streams = GeometryStreams.build(shape)
    let dag     = MeshPageCook.build(shape, geometryHead(shape, streams), streams.view(shape.indices.toSlice()))
    for sample in 24
    {
        let baseOnly = sample % 4 == 1 or sample % 4 == 2
        var watch: Time.Stopwatch
        watch.start()
        let cooked = expect ClusterLevel.cook(dag, baseOnly: baseOnly)
        let cutUs  = watch.elapsedMicroseconds()
        var delivery: Array!{u8}
        watch.reset()
        watch.start()
        appendCookedMesh(ref delivery, cooked, true)
        let deliveryUs = watch.elapsedMicroseconds()
        let parsed     = expect cookedLevelsOf(delivery.toSlice())
        Swag.require(parsed.levels.count > 1 and parsed.parts.count == (baseOnly ? 1 : parsed.levels.count))
        Console.printf("paged base-only %: cuts % us, delivery % us, % bytes\n", baseOnly, cutUs, deliveryUs, delivery.count)
    }
}
