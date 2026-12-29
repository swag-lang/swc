#global private

using Core, Core.Math

// Returns the primitive of a unit icosphere subdivided `levels` times, with its normals.
func spherePrimitive(levels: u32)->Primitive
{
    let sphere = icosphere(levels)
    var result: Primitive
    result.positions = sphere.positions
    result.normals   = sphere.positions
    result.indices   = sphere.indices
    return result
}

// Returns the streamed primitive `index` of the renderer.
func streamedMesh(renderer: *Renderer, index: u32)->*StreamedMesh => ref (unwrap renderer.meshStreaming).meshes[index]

// The cook of a primitive keeps level zero as imported, then coarser levels of about half the
// triangles each, whose errors grow within the bound of the cook; every level is the geometry
// the renderer writes, over its own vertices, and the descriptor lists them coarsest first.
#test
{
    let primitive = spherePrimitive(4)
    let cooked    = MeshCook.cook(ref primitive)
    Swag.require(cooked.levels.count >= 5 and cooked.levels.count <= MeshCook.MaxLevels)
    let level0 = expect geometryOf(cooked.levels[0].toSlice())
    Swag.require(level0.head.padding == 0 and level0.head.tailPadding == 0)
    Swag.require(level0.view.indices == primitive.indices.toSlice() and level0.view.vertices.count == primitive.positions.count)

    let bound = primitive.bounds().radius() * MeshCook.MaxRelativeError
    for index in 1 until cooked.levels.count
    {
        let info     = cooked.infos[index]
        let previous = cooked.infos[index - 1]
        let geometry = expect geometryOf(cooked.levels[index].toSlice())
        Swag.require(cast(f32, info.indexCount) <= previous.indexCount * MeshCook.LevelShare and info.indexCount * 4 >= previous.indexCount)
        Swag.require(info.error >= previous.error and info.error <= bound)
        Swag.require(info.bytes == cooked.levels[index].count and geometry.view.indices.count == info.indexCount)
        Swag.require(geometry.view.vertices.count < previous.indexCount)
        for vertex in geometry.view.indices
        {
            Swag.require(vertex < geometry.view.vertices.count)
        }
    }

    // The descriptor lists the levels coarsest first, as the parts of the pack.
    let descriptor = MeshCook.descriptorOf(cooked)
    let listed     = MeshCook.levelsOf(descriptor.toSlice())
    Swag.require(listed.count == cooked.levels.count)
    for index in listed.count
    {
        let info = cooked.infos[cooked.infos.count - 1 - index]
        Swag.require(listed[index].bytes == info.bytes and
                     listed[index].indexCount == info.indexCount and
                     listed[index].error == info.error)
    }

    Swag.require(MeshCook.levelsOf(descriptor.toSlice()[0 until descriptor.count - 1]).count == 0)

    // Cooking the same primitive again gives the same bytes.
    let again = MeshCook.cook(ref primitive)
    for index in cooked.levels.count
    {
        Swag.require(again.levels[index].toSlice() == cooked.levels[index].toSlice(), "the cook is not deterministic")
    }
}

// A primitive is cooked once: the first renderer reads it whole, cooks its levels and writes
// those the view needs, the coarsest from afar, then reads the others from the pack it wrote as
// the camera comes close. A second renderer reads the index of the pack, then only the levels
// the screen needs: the coarsest from afar, drawing its triangles alone, then each finer one as
// the camera comes close, until the frame draws level zero. With no error allowed, the finest
// level is read. Levels switch at once here, without a crossfade, and without shadows, whose
// views ask for finer levels than the far camera. A sphere of `subdivisions` 3 cooks classic
// levels; one of 4, past `MeshPageCook.MinTriangles`, cooks a cluster hierarchy whose cuts are
// its levels, read from the clusters they draw (std.prism.097).
func checkCookedLevels(subdivisions: u32, rawPages = false)
{
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeSpheresDocument(ref files, 1, subdivisions)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var near: OrbitCamera
    near.fit(scene.bounds())
    var far = near
    far.distance    = 2000
    far.sceneRadius = 2000

    let fullTriangles = cast(u64, icosphere(subdivisions).indices.count / 3)
    let paged         = fullTriangles >= MeshPageCook.MinTriangles
    var levelCount    = 0_u32
    scope
    {
        var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {directory: directory, racyWindow: 0, rawMeshPages: rawPages}})
        renderer.settings.shadows.enabled = false
        renderer.setMeshLevelFade(0)
        expect renderer.upload(ref scene)
        drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1)
        let stats = renderer.meshStreamingStats()
        Swag.require(stats.cooked == 1 and stats.levels >= 4 and stats.residentLevels < stats.levels)
        Swag.require(streamedMesh(ref renderer, 0).cook.paged == paged)
        levelCount = stats.levels
        let cache = unwrap renderer.cookCache
        cache.waitPublications()
        Swag.require(File.exists(cache.localPath(MeshCook.cooker(), streamedMesh(ref renderer, 0).cook.key)))

        // From afar the coarsest level is drawn, close by a finer one read from the pack, and
        // level zero where no error is allowed.
        expect renderer.render(ref world, far, target, {0, 0, 0, 1})
        let coarsest = streamedMesh(ref renderer, 0).levels.back().indexCount / 3
        Swag.require(renderer.meshStreamingStats().drawnTriangles == coarsest)
        drawMeshesUntil(ref renderer, ref world, near, target, func(_: *Renderer)->bool => true)
        expect renderer.render(ref world, near, target, {0, 0, 0, 1})
        Swag.require(renderer.meshStreamingStats().drawnTriangles > coarsest)
        renderer.setMeshLevelError(0)
        drawMeshesUntil(ref renderer, ref world, near, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().residentLevels == renderer.meshStreamingStats().levels)
        expect renderer.render(ref world, near, target, {0, 0, 0, 1})
        Swag.require(renderer.meshStreamingStats().drawnTriangles == fullTriangles)
    }

    var snapshot: ProfileSnapshot
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {directory: directory, racyWindow: 0, rawMeshPages: rawPages}})
    renderer.settings.shadows.enabled = false
    renderer.setMeshLevelFade(0)
    expect renderer.upload(ref scene)
    drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1)
    var stats    = renderer.meshStreamingStats()
    let streamed = streamedMesh(ref renderer, 0)
    let coarsest = streamed.levels.back().indexCount / 3
    Swag.require(stats.cooked == 1 and stats.levels == levelCount and stats.residentLevels == 1)
    Swag.require(stats.drawnTriangles == coarsest and stats.loader.bytesRead < streamed.levels[0].bytes)
    Swag.require(streamed.cuts == paged)
    Swag.require(streamed.pack != null and streamed.pack.localCook)
    if rawPages
    {
        let cache = unwrap renderer.cookCache
        let compact = expect cache.keyOf(MeshCook.recipe(ref scene.meshes[0].primitives[0].deferred, true))
        Swag.require(streamed.cook.key != compact and not streamed.clusters.isEmpty())
        for ref cluster in streamed.clusters.clusters
        {
            Swag.require(cluster.uploadReady)
        }
    }

    // Trace newly requested detail once the initial coarse delivery has settled.
    snapshot.durationMs = 60_000
    snapshot.collecting.store(snapshotNow())
    let streaming = unwrap renderer.meshStreaming
    streaming.loader.profileCapture = ref snapshot

    // Closer, finer levels: each frame draws its finest resident level within the error allowed.
    var previous = cast(u64, coarsest)
    var camera   = far
    for _ in 10
    {
        camera.distance    *= 0.5
        camera.sceneRadius = camera.distance
        drawMeshesUntil(ref renderer, ref world, camera, target, func(_: *Renderer)->bool => true)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        stats = renderer.meshStreamingStats()
        Swag.require(stats.drawnTriangles >= previous, "a closer view drew fewer triangles")
        previous = stats.drawnTriangles
    }

    Swag.require(stats.residentLevels > 1)
    renderer.setMeshLevelError(0)
    drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().residentLevels == renderer.meshStreamingStats().levels)
    expect renderer.render(ref world, far, target, {0, 0, 0, 1})
    Swag.require(renderer.meshStreamingStats().drawnTriangles == fullTriangles)

    Sync.scopedLock(ref snapshot.streamMutex)
    let publication = paged ? "Publish streamed cluster page" : "Publish streamed mesh level"
    var published = false
    for ref span in snapshot.streaming where span.name == publication
    {
        Swag.require(span.loadId and span.assetType == .Mesh)
        var found = false
        for ref earlier in snapshot.streaming where earlier.loadId == span.loadId and earlier.name != publication
        {
            found = found or earlier.end <= span.start
        }

        Swag.require(found)
        published = true
    }

    Swag.require(published)
}

#test
{
    checkCookedLevels(3)
    checkCookedLevels(4)
    checkCookedLevels(4, rawPages: true)
}

// A mesh rebuilds evicted classic detail from its source when budget room returns. The pack
// either disappeared after a successful cook or never fit in the cache in the first place.
func checkPacklessDetail(cacheBudget: u64)
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 1, 3)
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let scene = expect Scene.load(path, {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, localBudget: cacheBudget, racyWindow: 0}})
    renderer.settings.shadows.enabled = false
    renderer.setMeshLevelFade(0)
    expect renderer.upload(ref scene)
    let streaming = unwrap renderer.meshStreaming
    let mesh  = ref streaming.meshes[0]
    let cache = unwrap renderer.cookCache
    let allLevels = func(renderer: *Renderer)->bool
    {
        let mesh = streamedMesh(renderer, 0)
        return mesh.levels.count >= 4 and mesh.resident == 0
    }
    var far = camera
    far.distance = 1000
    far.sceneRadius = 1000
    drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1)
    cache.waitPublications()
    if cacheBudget
    {
        drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Renderer)->bool => streamedMesh(renderer, 0).packless)
        Swag.require(cache.stats().localCacheFull > 0 and not mesh.limitedCook, "cache pressure disabled an in-memory rebuild")
    }

    renderer.setMeshLevelError(0)
    drawMeshesUntil(ref renderer, ref world, camera, target, allLevels)
    if not cacheBudget
    {
        drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool
        {
            let mesh = streamedMesh(renderer, 0)
            return mesh.pack != null and mesh.stage == .Levels
        })
        Swag.require(mesh.localCook and File.exists(mesh.cookPath))
    }

    let pack = mesh.cookPath
    expect renderer.render(ref world, camera, target, {})
    let expected = renderer.meshStreamingStats().drawnTriangles
    let before   = renderer.meshLevelBytes
    var minimum  = 0_u64
    for level in mesh.proxy until mesh.levels.count
    {
        minimum += mesh.levels[level].bytes
    }

    renderer.setMeshMemoryBudget(minimum)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool
    {
        let mesh = streamedMesh(renderer, 0)
        return mesh.resident == mesh.proxy
    })
    Swag.require(renderer.meshLevelBytes == minimum and minimum < before)
    Swag.require(renderer.meshStreamingStats().drawnTriangles > 0)
    if not cacheBudget
    {
        expect File.delete(pack)
        streaming.source.reopen(pack)
    }

    let beforeRecovery = cache.stats()
    renderer.setMeshMemoryBudget(before + minimum)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => streamedMesh(renderer, 0).packless)
    Swag.require(not mesh.limitedCook, "cache eviction permanently disabled recovery from the source")
    drawMeshesUntil(ref renderer, ref world, camera, target, allLevels)
    expect renderer.render(ref world, camera, target, {})
    let recovered = renderer.meshStreamingStats().drawnTriangles
    Console.printf("packless classic levels: cache budget %, % bytes after trim, restored % bytes and % triangles\n",
                   cacheBudget, minimum, renderer.meshLevelBytes, recovered)
    Swag.require(recovered == expected and recovered * 3 == scene.meshes[0].primitives[0].deferred.indexCount)
    let afterRecovery = cache.stats()
    Swag.require(renderer.meshLevelBytes == before and (pack.isEmpty() or not File.exists(pack)))
    Swag.require(afterRecovery.published == beforeRecovery.published and afterRecovery.localCacheFull == beforeRecovery.localCacheFull)
}

#test
{
    checkPacklessDetail(0)
    checkPacklessDetail(4096)
}

// A coplanar classic mesh can lose triangles at exactly zero position error.
// A positive tolerance keeps the proxy, while zero streams and draws the original.
#test
{
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    const Cells = 16_u32
    let path  = writeFacesDocument(ref files, [DocumentFace{u: {0, 0, 1}, v: {0, 1, 0}}], Cells, ["{}"])
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    camera.yaw = Angle.fromDegrees(90)
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    renderer.settings.shadows.enabled = false
    renderer.setMeshLevelFade(0)
    renderer.setMeshLevelError(1)

    // Publish a valid classic pack with exact errors for a shared planar surface.
    // The regular cook's sampled distances can round up slightly on that surface.
    scope
    {
        var original  = expect Scene.load(path.toString())
        let primitive = ref original.meshes[0].primitives[0]
        for position in primitive.positions
        {
            primitive.colors.add(position.y == 0 ? Vector4{1, 0, 0, 1} : Vector4{1, 1, 1, 1})
        }

        var cooked = MeshCook.cook(primitive)
        Swag.require(cooked.levels.count > 1)
        for ref info in cooked.infos
        {
            Swag.require(info.error < 1e-5)
            info.error = 0
        }

        let cache   = unwrap renderer.cookCache
        let recipe  = MeshCook.recipe(ref scene.meshes[0].primitives[0].deferred, false)
        var source  = Prism.Streaming.FileSource.create()
        var loader  = Prism.Streaming.Loader.create({manual: true})
        let request = cache.requestLookup(ref loader, ref source, recipe, 1)
        loader.waitFor(request)
        let lookup = expect Cook.Lookup.decode(loader.data(request))
        loader.release(request)
        Swag.require(not lookup.key.isEmpty())
        let cook = MeshCook{key: lookup.key}
        discard cook.write(cooked, {}, cache)
        Swag.require(cache.lookup(MeshCook.cooker(), lookup.key).isHit())
    }

    expect renderer.upload(ref scene)

    let resident = func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1
    drawMeshesUntil(ref renderer, ref world, camera, target, resident)
    let mesh = streamedMesh(ref renderer, 0)
    Swag.require(not mesh.cook.paged and mesh.levels.count > 1)
    Swag.require(mesh.levels.back().error == 0 and mesh.resident == mesh.levels.count - 1)
    Swag.require(renderer.meshStreamingStats().drawnTriangles == mesh.levels.back().indexCount / 3)

    // Paused, it asks for none of the finer levels it lacks, even when it let its pack go, as after its own cook.
    let coarse = mesh.resident
    (unwrap renderer.meshStreaming).retireLevelPack(mesh)
    mesh.stage = .Resident
    renderer.setMeshPriority(0, 0)
    renderer.setMeshLevelError(0)
    for _ in 8
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    drawMeshesUntil(ref renderer, ref world, camera, target, resident)
    Swag.require(mesh.target < coarse and mesh.resident == coarse and mesh.stage == .Resident, "a paused mesh read a finer level")
    renderer.setMeshPriority(0, 1)
    drawMeshesUntil(ref renderer, ref world, camera, target, resident)
    Swag.require(mesh.resident == 0)
    Swag.require(renderer.meshStreamingStats().drawnTriangles == 2 * Cells * Cells)
}

// The frame measures the share of the screen each streamed primitive covers and the pixels its
// local units cover: the primitive the camera sees loads before the one behind it, and the
// priority its caller gives scales its need.
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 2, 2)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    expect renderer.upload(ref scene)

    // The camera looks at the first sphere along -Z; the second is far to its side.
    var camera: OrbitCamera
    camera.target      = {0, 0, 0}
    camera.distance    = 4
    camera.sceneRadius = 20
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let streaming = unwrap renderer.meshStreaming
    let seen      = streamedMesh(ref renderer, 0)
    let unseen    = streamedMesh(ref renderer, 1)
    Swag.require(seen.seen and seen.coverage > 0 and seen.scale > 0)
    Swag.require(not unseen.seen and unseen.coverage == 0)
    Swag.require(streaming.coarsePriority(seen) > streaming.coarsePriority(unseen))

    renderer.setMeshPriority(Swag.U32.Max, 0)
    renderer.setMeshPriority(1, 4)
    Swag.require(seen.priority == 1)
    Swag.require(Math.abs(streaming.need(unseen) - (MeshStreaming.UnseenNeed + 2)) < 1e-5)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 2)
    Swag.require(renderer.meshStreamingStats().failed == 0)
}

// Each frame can upload one decoded mesh. Turning at a fixed eye position and then
// teleporting each sends demand that moves the newly visible mesh ahead at the next boundary.
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 6, 2)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    scene.nodes[2].translation = {0, 0, 8}
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.neutralLighting = true
    renderer.setMeshUploadBudget(1)
    expect renderer.upload(ref scene)

    let streaming = unwrap renderer.meshStreaming
    waitForStreamLoader(ref streaming.loader)

    // Meshes of equal rank upload in delivery order, which is the order the loader completes the
    // reads. Take the deliveries now and sort them: the off-screen meshes then upload by index.
    discard renderer.prepareMeshUploads(streaming, false)
    Swag.require(streaming.ready.count == 6)
    streaming.ready.sort(func(left, right)->s32 => left.mesh <=> right.mesh)
    var camera = OrbitCamera{distance: 4, sceneRadius: 20}
    expect renderer.render(ref world, camera, target, {})
    Swag.require(streamedMesh(ref renderer, 0).whole and streaming.ready.count == 5)

    Swag.require(streaming.ready[0].mesh == 1)

    let eye = camera.position()
    camera.yaw    = Angle.fromDegrees(180)
    camera.target = {0, 0, 8}
    Swag.require((camera.position() - eye).length() < 1e-5)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(streaming.ready.count == 4 and streamedMesh(ref renderer, 2).seen)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(streamedMesh(ref renderer, 2).whole and not streamedMesh(ref renderer, 3).whole)
    Swag.require(renderer.meshStreamingStats().drawnTriangles > 0 and streaming.ready.count == 3)

    camera.yaw    = Angle.fromDegrees(0)
    camera.target = {5 * SphereSpacing, 0, 0}
    expect renderer.render(ref world, camera, target, {})
    Swag.require(streaming.ready.count == 2 and streamedMesh(ref renderer, 5).seen)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(streamedMesh(ref renderer, 5).whole and not streamedMesh(ref renderer, 4).whole)
    Swag.require(renderer.meshStreamingStats().drawnTriangles > 0 and streaming.ready.count == 1)
}

// A large whole geometry takes several frames and stays invisible until its final range is
// written. Deactivating it before that frees the pending buffers and a later activation restarts.
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 1, 4)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.neutralLighting = true
    const Budget = 128 * 1024_u64
    renderer.setMeshUploadBudget(Budget)
    expect renderer.upload(ref scene)

    let streaming = unwrap renderer.meshStreaming
    waitForStreamLoader(ref streaming.loader)
    let camera = OrbitCamera{distance: 4, sceneRadius: 3}
    expect renderer.render(ref world, camera, target, {})
    let partial = renderer.meshStreamingStats()
    Swag.require(partial.bytes == Budget and partial.resident == 0 and not partial.drawnTriangles)
    Swag.require(streaming.transfer.request.isValid())

    renderer.setMeshStreamingActive(0, false)
    Swag.require(not streaming.transfer.request.isValid())
    renderer.setMeshStreamingActive(0, true)
    waitForStreamLoader(ref streaming.loader)
    expect renderer.render(ref world, camera, target, {})
    let together = renderer.meshStreamingStats()
    Swag.require(together.bytes == Budget * 2 and together.resident == 0)

    expect renderer.render(ref world, camera, target, {})
    let complete = renderer.meshStreamingStats()
    let sphere   = spherePrimitive(4)
    let bytes    = sphere.positions.count * #sizeof(Vertex) + sphere.indices.count * #sizeof(u32)
    Swag.require(complete.bytes == Budget + bytes and complete.residentBytes == bytes)
    Swag.require(complete.resident == 1 and complete.drawnTriangles == sphere.indices.count / 3)
    Swag.require(not streaming.transfer.request.isValid())
}

// A ready classic refinement cannot take the only upload slot from a visible mesh's first draw.
#test
{
    var files    = documentFiles()
    let path     = writeSpheresDocument(ref files, 2, 0)
    let scene    = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var source: Streaming.MemorySource
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    expect renderer.upload(ref scene)

    let sphere  = spherePrimitive(0)
    let streams = GeometryStreams.build(ref sphere)
    let view    = streams.view(sphere.indices.toSlice())
    let head    = geometryHead(ref sphere, streams)
    renderer.setMeshUploadBudget(view.byteCount())
    var bytes: Array!{u8}
    encodeGeometry(ref bytes, head, view)
    source.add("level", bytes.toSlice())

    let streaming = unwrap renderer.meshStreaming
    for index in 2_u32
    {
        let mesh = ref streaming.meshes[index]
        streaming.active.add(index)
        mesh.stage    = .Levels
        mesh.seen     = true
        mesh.coverage = index == 0 ? 1 : 0.05
        mesh.proxy    = 0
        mesh.levels.resize(index == 0 ? 2 : 1)
        mesh.resident = cast(u32, mesh.levels.count)
        if index == 0
        {
            renderer.publishMeshLevel(mesh, 1, view, head, expect renderer.createGeometry(view))
        }

        let request = streaming.loader.request({source: ref source, resource: "level", size: bytes.count})
        mesh.levels[0].request = request
        streaming.owners.add(request.id(), index)
        streaming.loader.waitFor(request)
    }

    expect renderer.pumpStreaming(null, streaming, capped: true)
    Swag.require(renderer.primitives[1].indexCount != 0 and renderer.primitives[0].levelResident == 1,
                 "a visible mesh waited for a refinement of geometry that could already draw")
    expect renderer.pumpStreaming(null, streaming, capped: true)
    Swag.require(renderer.primitives[0].levelResident == 0)
}

// A refused replacement allocation keeps the previous index buffer bound until the new level fits.
#test
{
    var files    = documentFiles()
    let path     = writeSpheresDocument(ref files, 1, 0)
    var scene    = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var bytes:  Array!{u8}
    var source: Prism.Streaming.MemorySource
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene)

    let streaming = unwrap renderer.meshStreaming
    streaming.stop(0)
    let mesh    = ref streaming.meshes[0]
    let sphere  = spherePrimitive(0)
    let streams = GeometryStreams.build(ref sphere)
    let view    = streams.view(sphere.indices.toSlice())
    let head    = geometryHead(ref sphere, streams)
    mesh.levels.resize(2)
    mesh.resident = 2
    let fallback = expect renderer.createGeometry(view)
    renderer.publishMeshLevel(mesh, 1, view, head, fallback)
    Swag.require(renderer.primitives[0].indexCount != 0)

    // Simulate reopening the mesh's pack. Its new layout has only one level.
    mesh.levels.resize(1)
    mesh.resident = 1
    mesh.proxy    = 0
    mesh.stage    = .Levels
    mesh.seen     = true
    encodeGeometry(ref bytes, head, view)
    source.add("level", bytes.toSlice())
    let request = streaming.loader.request({source: ref source, resource: "level", size: bytes.count})
    mesh.levels[0].request = request
    streaming.owners.add(request.id(), 0)
    waitForStreamLoader(ref streaming.loader)

    device.bufferBudgetDenial = true
    device.bufferQuota        = 0
    expect renderer.pumpStreaming(null, streaming, capped: true)
    let held = ref renderer.primitives[0]
    Swag.require(held.levelCount == 2 and held.levelResident == 1 and held.indexCount == sphere.indices.count,
                 "the allocation refusal dropped the drawable classic level")
    Swag.require(renderer.meshLevels[held.levelFirst + held.levelResident].indices == fallback.indices)
    Swag.require(streaming.ready.count == 1 and mesh.levels[0].request == request)
    streaming.resetCameraDemand(renderer.primitives.toSlice())
    Swag.require(streaming.visible == 1 and streaming.missing == 0)

    device.bufferQuota = Swag.U32.Max
    expect renderer.pumpStreaming(null, streaming, capped: true)
    Swag.require(renderer.primitives[0].levelCount == 1 and renderer.primitives[0].indexCount == sphere.indices.count)
    Swag.require(streaming.ready.isEmpty() and not mesh.levels[0].request.isValid())
}

// A recook keeps the classic draw until the new base is complete, and the traced proxy until
// the replacement hierarchy is ready to publish.
#test
{
    var files    = documentFiles()
    let path     = writeSpheresDocument(ref files, 1, 0)
    let scene    = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var source: Streaming.MemorySource
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    const UploadBudget = 128 * 1024_u64
    renderer.setMeshUploadBudget(UploadBudget)
    renderer.settings.globalIllumination.enabled = true
    expect renderer.upload(ref scene)

    let streaming  = unwrap renderer.meshStreaming
    let mesh       = ref streaming.meshes[0]
    let fallback   = spherePrimitive(0)
    let oldStreams = GeometryStreams.build(ref fallback)
    let oldView    = oldStreams.view(fallback.indices.toSlice())
    mesh.levels.add({bytes: oldView.byteCount(), indexCount: cast(u32, oldView.indices.count)})
    mesh.resident = 1
    mesh.proxy    = 0
    let buffers = expect renderer.createGeometry(oldView)
    renderer.publishMeshLevel(mesh, 0, oldView, geometryHead(ref fallback, oldStreams), buffers)
    let traced = ref renderer.rayScene
    traced.awaitStaged()
    Swag.require(expect traced.update(ref device))
    let firstTriangle = traced.primitives[0].firstTriangle
    Swag.require(traced.primitives[0].triangleCount == oldView.indices.count / 3)

    let replacement = spherePrimitive(4)
    let streams     = GeometryStreams.build(ref replacement)
    let view        = streams.view(replacement.indices.toSlice())
    Swag.require(view.byteCount() > UploadBudget)

    var level: Array!{u8}
    encodeGeometry(ref level, geometryHead(ref replacement, streams), view)
    var cooked: CookedMesh
    cooked.infos.add({bytes: level.count, indexCount: cast(u32, view.indices.count)})
    cooked.levels.add(#move level)
    var bytes: Array!{u8}
    appendCookedMesh(ref bytes, cooked, pagedPack: false)
    source.add("recooked", bytes.toSlice())
    let request = streaming.loader.request({source: ref source, resource: "recooked", size: bytes.count})
    mesh.request      = request
    mesh.stage        = .Whole
    mesh.cook.enabled = true
    streaming.owners.add(request.id(), 0)
    streaming.loader.waitFor(request)

    let delivery = MeshDelivery{0, MeshStreaming.Whole, request}
    var spent    = 0_u64
    expect renderer.writeDelivery(streaming, delivery, ref spent, baseOnly: true)
    Swag.check(streaming.transfer.request == request and spent == UploadBudget)
    Swag.check(renderer.primitives[0].indexCount == oldView.indices.count and mesh.resident == 0)
    Swag.check(renderer.meshStreamingStats().residentBytes == oldView.byteCount())

    for _ in 16
    {
        if not mesh.request.isValid()
        {
            break
        }

        spent = 0
        expect renderer.writeDelivery(streaming, delivery, ref spent, baseOnly: true)
        if mesh.request.isValid()
        {
            Swag.check(renderer.primitives[0].indexCount == oldView.indices.count)
        }
    }

    Swag.check(not mesh.request.isValid() and not streaming.transfer.request.isValid())
    Swag.check(renderer.primitives[0].indexCount == view.indices.count and mesh.resident == 0)
    Swag.check(renderer.meshStreamingStats().residentBytes == view.byteCount())

    // Let the raster base finish before releasing the replacement's proxy worker.
    traced.awaitStaged()
    scope
    {
        var executor: Swag.Executor
        executor.start()
        defer executor.close()
        var gate = Sync.Event.create()
        let pending = traced.staged[0]
        pending.work.submit(func|ref gate|() { gate.wait() }, executor: ref executor)
        defer
        {
            gate.signal()
            pending.work.wait()
        }

        Swag.require(not expect traced.update(ref device), "publishing the raster base withdrew its still-needed traced proxy")
        Swag.require(traced.primitives[0].firstTriangle == firstTriangle and traced.primitives[0].triangleCount == oldView.indices.count / 3)
    }

    Swag.require(expect traced.update(ref device))
    Swag.require(traced.primitives[0].triangleCount == view.indices.count / 3 and traced.stats().proxies == 1)

    // A denied recook leaves the currently drawn mesh in place until the retry can publish.
    let retry = streaming.loader.request({source: ref source, resource: "recooked", size: bytes.count})
    mesh.request = retry
    mesh.stage   = .Whole
    mesh.seen    = true
    streaming.owners.add(retry.id(), 0)
    streaming.loader.waitFor(retry)
    device.bufferBudgetDenial = true
    device.bufferQuota        = 0
    expect renderer.pumpStreaming(null, streaming, capped: true)
    Swag.check(renderer.primitives[0].indexCount == view.indices.count and renderer.meshStreamingStats().residentBytes == view.byteCount())
    Swag.check(mesh.request == retry and not streaming.transfer.request.isValid())

    device.bufferQuota = Swag.U32.Max
    for _ in 16
    {
        if not mesh.request.isValid()
        {
            break
        }

        expect renderer.pumpStreaming(null, streaming, capped: true)
    }

    Swag.check(not mesh.request.isValid() and renderer.primitives[0].indexCount == view.indices.count)
    Swag.check(renderer.meshStreamingStats().residentBytes == view.byteCount())
}

// Nonconsecutive source vertices carry a UV set and a color. Check the
// complete record against separately assembled streams, including padding.
#test
{
    let shape   = spherePrimitive(0)
    var streams = GeometryStreams.build(ref shape)
    streams.extraSets = 1
    streams.hasColors = true
    for index in streams.vertices.count * 6
    {
        streams.extras.add(cast(f32, index) / 128)
    }

    const Used:  [5] u32 = [8, 0, 11, 5, 2]
    const Local: [9] u32 = [0, 1, 2, 0, 2, 3, 3, 2, 4]
    var gathered = GeometryStreams{extraSets: 1, hasColors: true}
    for vertex in Used
    {
        gathered.vertices.add(streams.vertices[vertex])
        gathered.extras.add(streams.extras.toSlice()[vertex * 6 until vertex * 6 + 6])
    }

    let head = geometryHead(ref shape, streams)
    var actual, expected: Array!{u8}
    encodeGeometry(ref expected, head, gathered.view(Local))
    encodeGeometry(ref actual, head, streams.view(Local), Used)
    Swag.require(actual.toSlice() == expected.toSlice())
}

// Two source vertices share a position and all base attributes. Weld them
// only if the extra stream also matches, keeping the first local index.
#test
{
    let shape   = spherePrimitive(0)
    var streams = GeometryStreams.build(ref shape)
    streams.vertices[9] = streams.vertices[3]
    streams.extraSets   = 1
    streams.extras.resize(streams.vertices.count * 2)
    var positions: Array!{Vector3}
    for vertex in streams.vertices
    {
        positions.add(vertex.position)
    }

    const Full:  [6] u32 = [9, 5, 7, 3, 7, 1]
    const Map:   [5] u32 = [9, 5, 7, 3, 1]
    const Local: [6] u32 = [0, 1, 2, 3, 2, 4]
    var subset: Array!{Vector3}
    for vertex in Map
    {
        subset.add(positions[vertex])
    }

    for variant in 2
    {
        streams.extras[9 * 2 + 1] = cast(f32, variant)
        let full = weldedSimplifier(positions.toSlice(), streams.view(Full), [])
        let page = weldedSimplifier(subset.toSlice(), streams.view(Local), [], Map)
        Swag.require(full.triangles().count == 6 and page.triangles().count == 6)
        Swag.require(full.triangles()[0] == (variant ? 9 : 3))
        Swag.require(page.triangles()[3] == (variant ? 3 : 0))
    }
}

// A third copy can match the second and differ from the first. The remap
// must also preserve a weld found earlier at vertex zero.
#test
{
    let shape   = spherePrimitive(0)
    var streams = GeometryStreams.build(ref shape)
    streams.vertices[2] = streams.vertices[0]
    streams.vertices[8] = streams.vertices[4]
    streams.vertices[9] = streams.vertices[4]
    streams.extraSets   = 1
    streams.extras.resize(streams.vertices.count * 2)
    streams.extras[4 * 2] = 1
    var positions: Array!{Vector3}
    for vertex in streams.vertices
    {
        positions.add(vertex.position)
    }

    const Input:    [6] u32 = [2, 4, 1, 9, 1, 3]
    const Expected: [6] u32 = [0, 4, 1, 8, 1, 3]
    let mesh = weldedSimplifier(positions.toSlice(), streams.view(Input), [])
    Swag.require(mesh.triangles() == Expected[0 to])
}

// Repeated attributes must choose their first local vertex both within
// the short list and after a high-valence position needs the full table.
#test
{
    let shape = spherePrimitive(1)
    for distinct in [4_u32, 10]
    {
        var streams = GeometryStreams.build(ref shape)
        streams.extraSets = 1
        streams.extras.resize(streams.vertices.count * 2)
        var indices, expected: Array!{u32}
        let attributes = streams.vertices[0]
        for vertex in distinct * 2
        {
            streams.vertices[vertex] = attributes
            let code = vertex % distinct
            streams.extras[vertex * 2] = cast(f32, code)
            indices.add([vertex, 20_u32, 21_u32])
            expected.add([code, 20_u32, 21_u32])
        }

        var positions: Array!{Vector3}
        for vertex in streams.vertices
        {
            positions.add(vertex.position)
        }

        let mesh = weldedSimplifier(positions.toSlice(), streams.view(indices.toSlice()), [])
        Swag.require(mesh.triangles() == expected.toSlice())
    }
}

// Reused storage can contain arbitrary bytes. Every alignment gap must
// be deterministic and the prefix preceding a record must be preserved.
#test
{
    let shape   = spherePrimitive(4)
    var streams = GeometryStreams.build(ref shape)
    let extra   = streams.vertices[0]
    streams.vertices.add(extra)
    streams.extraSets = 1
    streams.extras.resize(streams.vertices.count * 2)
    let head = geometryHead(ref shape, streams)
    let view = streams.view(shape.indices.toSlice())
    var reference, reused: Array!{u8}
    reference.resize(1024 * 1024)
    reference.resize(16)
    encodeGeometry(ref reference, head, view)
    reused.resize(reference.count)
    Memory.set(reused.storage(), 255, reused.count)
    reused.resize(16)
    encodeGeometry(ref reused, head, view)
    Swag.require(reused.count == reference.count and reused.count > 65536)
    for index in 16
    {
        Swag.require(reused[index] == 255)
    }

    Swag.require(reused.toSlice()[16 to ] == reference.toSlice()[16 to])
}

// The decoder delivers levels in reverse order. Check odd lengths, zero
// alignment gaps, the final flag and reuse of an existing allocation.
#test
{
    var mesh: CookedMesh
    for level in 5
    {
        var bytes: Array!{u8}
        bytes.resize(257 - level * 53)
        Memory.set(bytes.storage(), cast(u8, 31 + level), bytes.count)
        mesh.infos.add(CookedMeshLevel{bytes.count, cast(u32, (5 - level) * 3), 0})
        mesh.levels.add(#move bytes)
    }

    var output: Array!{u8}
    for published in [false, true]
    {
        output.clear()
        appendCookedMesh(ref output, mesh, published)
        let decoded = expect cookedLevelsOf(output.toSlice())
        Swag.require(decoded.pagedPack == published and decoded.parts.count == 5)
        var offset = MeshCook.descriptorOf(mesh).count
        for part, index in decoded.parts
        {
            for byte in offset until aligned(offset)
            {
                Swag.require(output[byte] == 0)
            }

            Swag.require(part == mesh.levels[4 - index].toSlice())
            offset = aligned(offset) + part.count
        }

        Swag.require(output.count == offset + 1 and output[offset] == cast(u8, published))
        Memory.set(output.storage(), 255, output.count)
    }
}

// Compare the complete appended bytes on both sides of the parallel
// threshold, with a non-aligned prefix and a partial final copy.
#test
{
    const Limit = 1024_u64 * 1024
    var source: Array!{u8}
    source.resize(Limit + 37)
    for ref byte, i in source
    {
        deref byte = cast(u8, (i * 59 + (i >> 16)) & 255)
    }

    for size in [Limit - 1, Limit, Limit + 37]
    {
        var output: Array!{u8}
        output.reserve(size + 3)
        output.add([9_u8, 8, 7])
        let bytes = source.toSlice()[0 until size]
        appendCookedBytes(ref output, bytes)
        Swag.require(output.count == size + 3)
        Swag.require(output[0] == 9 and output[1] == 8 and output[2] == 7)
        Swag.require(output.toSlice()[3 to ] == bytes)
    }
}

// A base arriving during a partial refinement should take the next upload allowance.
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 2, 0)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    let streaming = unwrap renderer.meshStreaming
    let detail = ref streaming.meshes[0]
    let base   = ref streaming.meshes[1]
    for index in 2_u32
    {
        let mesh = ref streaming.meshes[index]
        mesh.stage    = .Levels
        mesh.seen     = true
        mesh.coverage = 0.1
        mesh.scale    = 16
        mesh.proxy    = index == 0 ? 1 : 0
        mesh.levels.resize(index == 0 ? 2 : 1)
        mesh.resident = cast(u32, mesh.levels.count)
    }

    streaming.active.add(0)
    let coarsePrimitive = spherePrimitive(0)
    let coarseStreams   = GeometryStreams.build(ref coarsePrimitive)
    let coarse          = coarseStreams.view(coarsePrimitive.indices.toSlice())
    detail.levels[1].error = 1
    renderer.publishMeshLevel(detail, 1, coarse, geometryHead(ref coarsePrimitive, coarseStreams), expect renderer.createGeometry(coarse))

    const Allowance = MeshStreaming.MinUploadBytes
    renderer.setMeshUploadBudget(Allowance)
    let finePrimitive = spherePrimitive(5)
    let fineStreams   = GeometryStreams.build(ref finePrimitive)
    let fine          = fineStreams.view(finePrimitive.indices.toSlice())
    var fineBytes: Array!{u8}
    encodeGeometry(ref fineBytes, geometryHead(ref finePrimitive, fineStreams), fine)
    Swag.require(fine.byteCount() > Allowance * 4)
    let fineData = fineBytes.toSlice()
    let fineRequest = streaming.loader.request({decode: func|fineData|(context: *Streaming.DecodeContext) { context.output.add(fineData) }})
    detail.levels[0].request = fineRequest
    streaming.owners.add(fineRequest.id(), 0)
    streaming.loader.waitFor(fineRequest)
    expect renderer.pumpStreaming(null, streaming, capped: true)
    Swag.require(streaming.transfer.request == fineRequest and streaming.transfer.progress == Allowance)
    Swag.require(detail.resident == 1 and renderer.primitives[0].indexCount != 0)

    let basePrimitive = spherePrimitive(4)
    let baseStreams   = GeometryStreams.build(ref basePrimitive)
    let baseGeometry  = baseStreams.view(basePrimitive.indices.toSlice())
    var baseBytes: Array!{u8}
    encodeGeometry(ref baseBytes, geometryHead(ref basePrimitive, baseStreams), baseGeometry)
    Swag.require(baseGeometry.byteCount() > Allowance and baseGeometry.byteCount() <= Allowance * 2)
    let baseData = baseBytes.toSlice()
    let baseRequest = streaming.loader.request({decode: func|baseData|(context: *Streaming.DecodeContext) { context.output.add(baseData) }})
    streaming.active.add(1)
    base.levels[0].request = baseRequest
    streaming.owners.add(baseRequest.id(), 1)
    streaming.loader.waitFor(baseRequest)

    expect renderer.pumpStreaming(null, streaming, capped: true)
    Swag.require(renderer.primitives[1].indexCount == 0, "a partial base must stay hidden")
    expect renderer.pumpStreaming(null, streaming, capped: true)
    Swag.require(renderer.primitives[1].indexCount == basePrimitive.indices.count,
                 "the visible base waited behind a partial refinement")
    Swag.require(detail.resident == 1 and not base.levels[0].request.isValid())
    Swag.require(streaming.transfer.request == fineRequest and streaming.transfer.progress >= Allowance)

    for _ in (fine.byteCount() + Allowance - 1) / Allowance
    {
        expect renderer.pumpStreaming(null, streaming, capped: true)
    }

    Swag.require(detail.resident == 0 and not streaming.transfer.request.isValid())
    Swag.require(renderer.meshAdmissionBytes() == renderer.meshResidentBytes())
}

// A refused base should spend only its recorded copies and leave room for a smaller base.
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 3, 0)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let largePrimitive = spherePrimitive(4)
    let smallPrimitive = spherePrimitive(2)
    let largeStreams = GeometryStreams.build(ref largePrimitive)
    let smallStreams = GeometryStreams.build(ref smallPrimitive)
    let large = largeStreams.view(largePrimitive.indices.toSlice())
    let small = smallStreams.view(smallPrimitive.indices.toSlice())
    var largeBytes, smallBytes: Array!{u8}
    encodeGeometry(ref largeBytes, geometryHead(ref largePrimitive, largeStreams), large)
    encodeGeometry(ref smallBytes, geometryHead(ref smallPrimitive, smallStreams), small)
    let vertexBytes = large.streams()[0].count
    let indexBytes  = large.streams()[2].count
    Swag.require(large.byteCount() >= MeshStreaming.MinUploadBytes and vertexBytes + small.byteCount() <= large.byteCount())
    Swag.require(small.streams()[0].count < Math.min(vertexBytes, indexBytes) and small.streams()[2].count < indexBytes)

    for deniedSize, attempt in [vertexBytes, indexBytes, vertexBytes, MeshStreaming.MinUploadBytes]
    {
        var device: RecordingDevice
        var renderer = expect Renderer.create(ref device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
        let partial = attempt == 3
        renderer.setMeshUploadBudget(partial ? deniedSize : large.byteCount())
        expect renderer.upload(ref scene)
        let streaming = unwrap renderer.meshStreaming
        let payloads  = [largeBytes.toSlice(), smallBytes.toSlice(), smallBytes.toSlice()]
        let coverages: [3] f32 = [1, 0.1, 0.05]
        let expired   = attempt == 2
        for index in (expired ? 3_u32 : 2_u32)
        {
            let mesh = ref streaming.meshes[index]
            let data = payloads[index]
            let load = streaming.loader.request({decode: func|data|(context: *Streaming.DecodeContext) { context.output.add(data) }})
            streaming.active.add(index)
            streaming.owners.add(load.id(), index)
            mesh.request  = load
            mesh.stage    = .Whole
            mesh.seen     = true
            mesh.coverage = coverages[index]
            streaming.loader.waitFor(load)
        }

        if partial
        {
            device.refusedWriteSize = Math.min(deniedSize, vertexBytes)
        }
        else
        {
            device.refusedBufferSize = deniedSize
        }
        device.bufferBudgetDenial = true
        let budget = StreamingFrameBudget.start(expired, 33)
        if expired
        {
            Threading.Thread.sleep(5_ms)
            Swag.require(not budget.hasRoom())
        }

        expect renderer.pumpStreaming(null, streaming, capped: true, budget: budget)
        if expired
        {
            // The first reserved turn tried the higher-ranked base and wrote nothing.
            Swag.require(renderer.primitives[1].indexCount == 0 and streaming.bytes == 0)
            expect renderer.pumpStreaming(null, streaming, capped: true, budget: budget)
        }

        Swag.require(renderer.primitives[0].indexCount == 0 and not streaming.meshes[0].whole)
        Swag.require(renderer.primitives[1].indexCount == smallPrimitive.indices.count and streaming.meshes[1].whole,
                     "the refused base left no upload room for the smaller base")
        let abandoned = not partial and deniedSize == indexBytes ? vertexBytes : 0_u64
        Swag.require(streaming.bytes == abandoned + small.byteCount(), "the pass must count the copies it recorded")
        Swag.require(renderer.meshResidentBytes() == small.byteCount())
        Swag.require(renderer.meshAdmissionBytes() == small.byteCount(), "a refused first copy retained its destination")

        if expired
        {
            Swag.require(renderer.primitives[2].indexCount == 0, "one expired pass may publish only one base")
            // A successful reserved turn restores the usual priority order for the next one.
            expect renderer.pumpStreaming(null, streaming, capped: true, budget: budget)
            Swag.require(renderer.primitives[2].indexCount == 0)
            expect renderer.pumpStreaming(null, streaming, capped: true, budget: budget)
            Swag.require(renderer.primitives[2].indexCount == smallPrimitive.indices.count)
        }
    }
}

// An exhausted compatible Vulkan heap can deny a large mesh even when another heap has room.
// The smaller read can use the other heap, and the large mesh resumes when room returns.
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 2, 4)
    let asset = expect Scene.load(path.toString())
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let largePrimitive = ref asset.meshes[0].primitives[0]
    let largeStreams   = GeometryStreams.build(largePrimitive)
    let large          = largeStreams.view(largePrimitive.indices.toSlice())

    let smallPrimitive = spherePrimitive(0)
    let smallStreams   = GeometryStreams.build(ref smallPrimitive)
    let small          = smallStreams.view(smallPrimitive.indices.toSlice())
    var encoded: Array!{u8}
    encodeGeometry(ref encoded, geometryHead(ref smallPrimitive, smallStreams), small)
    var source: Streaming.MemorySource
    source.add("small", encoded.toSlice())

    var device: RecordingDevice
    const HeapBytes = 512 * 1024 * 1024_u64
    device.memory = {heapCount: 2, measured: true}
    device.memory.heaps[0] = {size: HeapBytes, budget: HeapBytes, usage: HeapBytes, deviceLocal: true}
    device.memory.heaps[1] = {size: HeapBytes, budget: HeapBytes, usage: HeapBytes / 2, deviceLocal: true}
    var renderer = expect Renderer.create(ref device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.setMeshUploadBudget(large.byteCount())
    expect renderer.upload(ref scene)
    let streaming = unwrap renderer.meshStreaming
    Swag.require(streaming.loader.isIdle())
    streaming.loader.stop()
    let stagingBudget = encoded.count * 2
    streaming.loader = Streaming.Loader.create({stagingBudget: stagingBudget})
    streaming.active.add(0)
    let blocked = ref streaming.meshes[0]
    blocked.seen     = true
    blocked.coverage = 1
    streaming.loadWhole(0, false)
    let first = blocked.request
    streaming.loader.waitFor(first)
    Swag.require(streaming.loader.state(first) == .Ready and streaming.loader.stats().stagingBytes > stagingBudget)

    device.refusedBufferSize  = large.streams()[0].count
    device.bufferVulkanDenialHeaps = 1
    let fitting = ref streaming.meshes[1]
    let second  = streaming.loader.request({source: ref source, resource: "small", size: encoded.count})
    streaming.active.add(1)
    streaming.owners.add(second.id(), 1)
    fitting.request  = second
    fitting.stage    = .Whole
    fitting.seen     = true
    fitting.coverage = 0.1
    Swag.require(streaming.loader.state(second) == .Queued)

    expect renderer.pumpStreaming(null, streaming, capped: true)
    let staged = streaming.loader.stats()
    Console.printf("mesh staging: % of % bytes held after the refusal, % reads queued, % in flight\n",
                   staged.stagingBytes, stagingBudget, staged.queued, staged.reading)
    Swag.require(staged.stagingBytes <= stagingBudget, "the refused base left the staging budget occupied")
    Threading.waitUntil("the smaller mesh streams behind the refused base", func|renderer = ref renderer, fitting|()->bool
    {
        discard expect renderer.serviceStreaming()
        return fitting.whole
    })

    Swag.require(not blocked.whole and streaming.loader.stats().stagingBytes == 0)

    // An increase on the other heap must leave the refused mesh waiting.
    let before = device.memory.localUsage()
    device.memory.heaps[1].usage = HeapBytes / 4
    renderer.followDeviceMemory(settle: false)
    renderer.retryBlockedMeshUploads(streaming)
    Swag.require(blocked.uploadRetry and not blocked.request.isValid())

    // Return room to the compatible heap while restoring the previous aggregate usage.
    device.refusedBufferSize = 0
    device.memory.heaps[0].usage = HeapBytes * 3 / 4
    device.memory.heaps[1].usage = HeapBytes * 3 / 4
    Swag.require(device.memory.localUsage() == before)
    renderer.followDeviceMemory(settle: false)
    renderer.retryBlockedMeshUploads(streaming)
    Swag.require(blocked.request.isValid())
    Threading.waitUntil("the formerly refused base recovers", func|renderer = ref renderer, blocked|()->bool
    {
        discard expect renderer.serviceStreaming()
        return blocked.whole
    })

    Swag.require(renderer.primitives[0].indexCount == largePrimitive.indices.count)
    Swag.require(renderer.primitives[1].indexCount == smallPrimitive.indices.count)
    Swag.require(streaming.loader.stats().stagingBytes == 0)
}
