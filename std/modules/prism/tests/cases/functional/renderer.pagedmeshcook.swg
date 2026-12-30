#global private

using Core

enum PackAvailability
{
    Available
    MissingAtLookup
    MissingAtRead
    RestoredAfterRead
}

func referenceCuts(path: string)->CookedMesh
{
    let scene   = expect Scene.load(path)
    let shape   = ref scene.meshes[0].primitives[0]
    let streams = GeometryStreams.build(shape)
    let dag     = MeshPageCook.build(shape, geometryHead(shape, streams), streams.view(shape.indices.toSlice()))
    return expect ClusterLevel.cook(dag)
}

func requireCompleteCuts(data: [..] const u8, reference: CookedMesh)
{
    let cooked = expect cookedLevelsOf(data)
    Swag.require(not cooked.pagedPack and cooked.parts.count == reference.levels.count)
    for part, number in cooked.parts
    {
        let level = reference.levels.count - 1 - number
        Swag.require(part == reference.levels[level].toSlice())
        Swag.require(cooked.levels[number].indexCount == reference.infos[level].indexCount)
        Swag.require(cooked.levels[number].error == reference.infos[level].error)
    }
}

// The first delivery holds one cut. The reopened pack serves the rest, or the renderer
// rebuilds the complete delivery while the coarsest cut stays drawable.
#test
{
    var files     = documentFiles()
    let path      = writeWavesDocument(ref files, 48, 0.025)
    let reference = referenceCuts(path.toString())
    let scene     = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    Swag.require(reference.levels.count > 2)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    for availability in [PackAvailability.Available, .MissingAtLookup, .MissingAtRead, .RestoredAfterRead]
    {
        let directory = cookDirectory()
        defer catch Directory.delete(directory, true)
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        let target = expect gpu.createTarget({width: 64, height: 64})
        defer gpu.destroyTarget(target)
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        renderer.settings.shadows.enabled = false
        renderer.setMeshLevelFade(0)
        renderer.setMeshLevelError(100)
        expect renderer.upload(ref scene)
        let streaming = unwrap renderer.meshStreaming
        let mesh      = ref streaming.meshes[0]
        let cache     = unwrap renderer.cookCache
        streaming.loader.waitFor(mesh.head)
        streaming.readLookup(0)
        streaming.loader.waitFor(mesh.request)

        let cold = expect cookedLevelsOf(streaming.loader.data(mesh.request))
        Swag.require(cold.pagedPack and cold.parts.count == 1 and cold.levels.count == reference.levels.count)
        cache.waitPublications()
        Swag.require(cold.parts[0] == reference.levels.back().toSlice())
        for info, number in cold.levels
        {
            let expected = reference.infos[reference.infos.count - 1 - number]
            Swag.require(info.indexCount == expected.indexCount and info.error == expected.error)
        }

        if availability != .Available
        {
            let key       = mesh.cook.key
            let packPath  = cache.localPath(MeshCook.cooker(), key)
            let original  = expect File.readAllBytes(packPath.toString())
            let published = cache.stats().published
            if availability == .MissingAtLookup
            {
                cache.remove(MeshCook.cooker(), key)
            }

            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            Swag.require(mesh.reopen and mesh.awaitingClusters)
            Swag.require(renderer.meshStreamingStats().drawnTriangles == reference.infos.back().indexCount / 3)
            streaming.loader.waitFor(mesh.head)
            if availability != .MissingAtLookup
            {
                cache.remove(MeshCook.cooker(), key)
            }

            Swag.require(not File.exists(packPath.toString()))
            streaming.readLookup(0)
            if availability != .MissingAtLookup
            {
                let header = mesh.head
                streaming.loader.waitFor(header)
                Swag.require(streaming.loader.state(header) == .Failed)
                if availability == .RestoredAfterRead
                {
                    expect Cook.writeReplacing(packPath.toString(), original.toSlice())
                }

                streaming.deliver(header)
            }

            if availability == .MissingAtRead
            {
                // The coarse cut remains drawable and no rebuild starts before the view needs detail.
                Swag.require(mesh.packless and not mesh.limitedCook and not mesh.request.isValid())
                Swag.require(renderer.primitives[0].indexCount == reference.infos.back().indexCount and cache.stats().published == published)
            }
            else
            {
                Swag.require(mesh.packless and mesh.request.isValid())
                Swag.require(renderer.primitives[0].indexCount == reference.infos.back().indexCount)
                streaming.loader.waitFor(mesh.request)
                requireCompleteCuts(streaming.loader.data(mesh.request), reference)
            }

            renderer.setMeshLevelError(0)
            drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().residentLevels == renderer.meshStreamingStats().levels)
            Swag.require(renderer.meshStreamingStats().drawnTriangles == reference.infos[0].indexCount / 3)
            Swag.require(cache.stats().published == published)
        }
        else
        {
            drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => (unwrap renderer.meshStreaming).meshes[0].cuts)
            Swag.require(mesh.pack and mesh.levels.count == reference.levels.count)
            for level, number in mesh.levels
            {
                let request = streaming.requestCut(mesh, level.threshold, 1)
                defer streaming.loader.release(request)
                streaming.loader.waitFor(request)
                Swag.require(streaming.loader.data(request) == reference.levels[number].toSlice())
            }
        }
    }
}

// A read-only tier cannot publish, so the first delivery must already hold every cut.
#test
{
    var files     = documentFiles()
    let path      = writeWavesDocument(ref files, 48, 0.025)
    let reference = referenceCuts(path.toString())
    let scene     = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory, access: .Read}]})
    let streaming = MeshStreaming.create(ref cache, true)
    defer MeshStreaming.close(streaming)
    let file = Memory.new!{PrimitiveFile}()
    deref file = scene.meshes[0].primitives[0].deferred
    streaming.meshes.add({file: file, cook: {paged: true}})
    streaming.start(1)
    let mesh = ref streaming.meshes[0]
    streaming.loader.waitFor(mesh.head)
    streaming.readLookup(0)
    streaming.loader.waitFor(mesh.request)
    requireCompleteCuts(streaming.loader.data(mesh.request), reference)
    cache.waitPublications()
    Swag.require(cache.stats().published == 0)
}

// Rendering the coarsest cut must not open the pack while publication is blocked.
#test
{
    if Swag.jit()
    {
        return
    }

    var files     = documentFiles()
    let path      = writeWavesDocument(ref files, 48, 0.025)
    let reference = referenceCuts(path.toString())
    let scene     = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    for failWrite in [false, true]
    {
        let directory = cookDirectory()
        defer catch Directory.delete(directory, true)
        var gate:   CookWriteGate
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        let target = expect gpu.createTarget({width: 64, height: 64})
        defer gpu.destroyTarget(target)
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        var burst: CookWriteBurst
        defer gate.release()
        let cache = unwrap renderer.cookCache

        // The renderer publishes its BRDF table from the shared pool. Behind the gate, that
        // write would hold a worker that the cook needs.
        renderer.baker.cache.wait()
        cache.beforeLocalWrite = func|ref gate|(name: string) { gate.hold(name) }
        renderer.settings.shadows.enabled = false
        expect renderer.upload(ref scene)
        let streaming = unwrap renderer.meshStreaming
        let mesh      = ref streaming.meshes[0]
        streaming.loader.waitFor(mesh.head)
        streaming.readLookup(0)
        streaming.loader.waitFor(mesh.request)
        let pack = cache.localPath(MeshCook.cooker(), mesh.cook.key)

        burst.saturate(cache)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let stats = renderer.meshStreamingStats()
        Swag.require(stats.drawnTriangles == reference.infos.back().indexCount / 3 and stats.pendingPacks == 1)
        Swag.require(not mesh.reopen and not mesh.head.isValid() and not File.exists(pack.toString()))
        Swag.require(renderer.streamingNeedsService())
        if failWrite
        {
            expect Directory.create(pack.toString(), true)
        }

        gate.release()
        burst.finish()
        cache.waitPublications()
        if failWrite
        {
            streaming.followDemandOf(0)
            Swag.require(mesh.packless and not mesh.limitedCook and not mesh.request.isValid() and not mesh.head.isValid())
            Swag.require(cache.stats().localWriteFailures == 1)
            Swag.require(renderer.primitives[0].indexCount == reference.infos.back().indexCount)

            renderer.setMeshLevelError(0)
            drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().residentLevels == renderer.meshStreamingStats().levels)
            Swag.require(renderer.meshStreamingStats().drawnTriangles == reference.infos[0].indexCount / 3)
            Swag.require(cache.stats().localWriteFailures == 1)
        }
        else
        {
            drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => (unwrap renderer.meshStreaming).meshes[0].cuts)
            Swag.require(mesh.pack and not mesh.packless)
        }
    }
}

// A cook waiting for memory holds no geometry reads. Releasing the first
// reservation lets the waiting mesh start and publish through its normal path.
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 48, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let file = Memory.new!{PrimitiveFile}()
    deref file = scene.meshes[0].primitives[0].deferred
    let bytes = MeshCook.workingBytes(file, true)
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}], cookMemoryBudget: bytes})
    let streaming = MeshStreaming.create(ref cache, true)
    defer MeshStreaming.close(streaming)
    streaming.meshes.add({file: file, cook: {paged: true}})
    var earlier = cache.reserveCookMemory(bytes)
    streaming.start(1)
    let mesh = ref streaming.meshes[0]
    streaming.loader.waitFor(mesh.head)
    let read = streaming.loader.stats().bytesRead
    streaming.readLookup(0)
    Swag.require(mesh.waitingCook and streaming.pendingCooks == 1 and not mesh.request.isValid())
    streaming.followDemandOf(0)
    Swag.require(streaming.loader.stats().bytesRead == read)
    earlier = {}
    streaming.followDemandOf(0)
    Swag.require(not mesh.waitingCook and streaming.pendingCooks == 0 and mesh.request.isValid())
    streaming.loader.waitFor(mesh.request)
    Swag.require(streaming.loader.state(mesh.request) == .Ready)
    cache.waitPublications()
    Swag.require(streaming.loader.publication(mesh.request).state() == .Committed)

    // The finished cook gave its workspace back, and keeps the charge of what waits for delivery.
    Swag.require(cache.reserveCookMemory(1).hasValue() and not cache.reserveCookMemory(bytes).hasValue())
    streaming.stop(0)
    Swag.require(cache.reserveCookMemory(bytes).hasValue())
}
