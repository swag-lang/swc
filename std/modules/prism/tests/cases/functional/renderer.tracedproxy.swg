#global private

using Core, Core.Math

// Returns a streamed primitive of four levels of `bytes` bytes each, finest first, of errors 0,
// 0.01, 0.04 and 0.2 local units, seen where a local unit covers `scale` pixels, holding the
// levels from `resident` on, and traced through level `proxy`.
func proxiedMesh(bytes: [4] u64, scale: f32, resident, proxy: u32, seen = true)->StreamedMesh
{
    let errors: [4] f32 = [0, 0.01, 0.04, 0.2]
    var result: StreamedMesh
    result.stage    = .Levels
    result.scale    = scale
    result.seen     = seen
    result.resident = resident
    result.drawn    = NoLevel
    result.proxy    = proxy
    for level in 4
    {
        result.levels.add(StreamedMeshLevel{error: errors[level], indexCount: 3, bytes: bytes[level]})
    }

    return result
}

// Returns the vertex streams and indices of a unit icosphere subdivided `levels` times.
func sphereStreams(levels: u32)->struct {streams: GeometryStreams, indices: Array!{u32}}
{
    let sphere = icosphere(levels)
    var primitive: Primitive
    primitive.positions = sphere.positions
    primitive.normals   = sphere.positions
    primitive.indices   = sphere.indices
    var result: #returntype
    result.streams = GeometryStreams.build(ref primitive)
    result.indices = sphere.indices
    return result
}

// The traced scene takes the coarsest level whose error is below the bound, level zero when
// none is, and the coarsest when nothing is traced. The memory plan holds every level from the
// proxy to the coarsest whatever the view, while the proxies stay within their share of the budget,
// and streams them right after the coarsest one; the finer levels compete for what is left. Past
// that share the proxy becomes coarser, for good.
#test
{
    let bytes: [4] u64 = [800, 400, 200, 100]
    let levels         = proxiedMesh(bytes, 0, 3, NoLevel).levels
    Swag.require(proxyLevelOf(levels.toSlice(), 0.5) == 3)
    Swag.require(proxyLevelOf(levels.toSlice(), 0.2) == 2, "a level whose error equals the bound is not below it")
    Swag.require(proxyLevelOf(levels.toSlice(), 0.05) == 2)
    Swag.require(proxyLevelOf(levels.toSlice(), 0.04) == 1)
    Swag.require(proxyLevelOf(levels.toSlice(), 0.001) == 0)
    Swag.require(proxyLevelOf(levels.toSlice(), 0) == 0)
    Swag.require(proxyLevelOf(levels.toSlice(), -1) == 3, "a primitive nothing traces takes no proxy")

    var streaming = MeshStreaming.create(null, false)
    defer Memory.delete(streaming)
    streaming.meshes.add(proxiedMesh(bytes, 0, 3, 1, false))
    streaming.meshes.add(proxiedMesh(bytes, 200, 3, NoLevel))
    streaming.active.add(0)
    streaming.active.add(1)
    let traced = ref streaming.meshes[0]
    let near   = ref streaming.meshes[1]

    // Unseen, the traced primitive keeps its proxy: 700 bytes with its coarser levels, and 100 for
    // the other coarsest level. What is left goes to the finer levels the screen needs.
    streaming.plan(1400)
    Swag.require(traced.target == 1 and near.target == 1, "the proxy is not a fixed cost of the plan")

    // Every level of the traced primitive resident and unseen: its level zero goes first, the
    // proxy never.
    traced.resident = 0
    streaming.plan(1400)
    Swag.require(traced.target == 1 and near.target == 1, "the plan evicted a proxy level")
    streaming.plan(Swag.U64.Max)
    Swag.require(traced.target == 0 and near.target == 0)

    // Once the traced scene holds its own copy, the level goes with the others of an unseen mesh.
    traced.traced = true
    streaming.plan(0)
    Swag.require(traced.target == 3 and near.target == 3)
    Swag.require(streaming.levelPriority(traced, 3) - streaming.levelPriority(traced, 1) > MeshStreaming.ProxyLag)
    traced.traced = false

    // The levels down to the proxy come right after the coarsest one, the finer ones after.
    traced.seen  = true
    traced.scale = 1
    let coarse = streaming.levelPriority(traced, 3)
    Swag.require(streaming.levelPriority(traced, 2) == coarse - MeshStreaming.ProxyLag)
    Swag.require(streaming.levelPriority(traced, 1) == coarse - MeshStreaming.ProxyLag)
    Swag.require(streaming.levelPriority(traced, 0) < coarse - MeshStreaming.ProxyLag)
    Swag.require(streaming.stats().proxyBytes == 600)

    // 800 bytes past the coarsest levels leave 400 to the proxies: the proxy of 600 becomes the one
    // of 200, and stays so once there is room again.
    streaming.plan(1000)
    Swag.require(traced.proxy == 2 and streaming.stats().proxyBytes == 200, "a proxy past the share did not become coarser")
    streaming.plan(Swag.U64.Max)
    Swag.require(traced.proxy == 2)
}

// A withdrawn proxy keeps its storage until its worker ends, without joining the worker.
#test
{
    var gate: Sync.Event
    gate.init()
    var executor: Swag.Executor
    executor.start()
    defer executor.close()

    var traced: RayScene
    traced.spans.resize(1)
    let proxy = Memory.new!{StagedProxy}()
    proxy.counted = 1
    traced.staged.add(proxy)
    traced.stagedTriangles = 1
    proxy.work.submit(func|ref gate|()
    {
        gate.wait()
    },
                      executor: ref executor)

    traced.withdraw(0)
    Swag.require(traced.staged.isEmpty() and traced.stagedTriangles == 0)
    Swag.require(traced.retired.count == 1 and proxy.work.isPending() and proxy.cancelled.isRaised())
    gate.signal()
    proxy.work.wait()

    var device: RecordingDevice
    let changed = expect traced.update(ref device)
    Swag.require(not changed and traced.retired.isEmpty())
}

// A delivered proxy borrows the ready geometry through its conversion and
// releases it even when the renderer changes scenes during the build.
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 1, 0)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var source: Streaming.MemorySource
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.settings.globalIllumination.enabled = true
    expect renderer.upload(ref scene)

    var wide = sphereStreams(0)
    wide.streams.vertices.resize(65_536)
    wide.streams.extras.resize(wide.streams.vertices.count * 2)
    wide.streams.extras[0] = 0.125
    wide.streams.extras[1] = 0.25
    wide.streams.extraSets = 1
    let view = wide.streams.view(wide.indices.toSlice())
    var level: Array!{u8}
    encodeGeometry(ref level, {extraSets: 1}, view)
    source.add("wide level", level.toSlice())
    renderer.setMeshUploadBudget(view.byteCount())

    let streaming = unwrap renderer.meshStreaming
    let mesh      = ref streaming.meshes[0]
    let traced    = ref renderer.rayScene
    mesh.stage    = .Levels
    mesh.proxy    = 0
    mesh.resident = 1
    mesh.levels.add({bytes: view.byteCount(), indexCount: cast(u32, view.indices.count)})
    for iteration in 2
    {
        let request = streaming.loader.request({source: ref source, resource: "wide level", size: level.count})
        mesh.levels[0].request = request
        streaming.owners.add(request.id(), 0)
        streaming.loader.waitFor(request)

        // Another cook would bring another proxy, which replaces the first.
        mesh.traced = false
        var spent = 0_u64
        expect renderer.writeDelivery(streaming, {0, 0, request}, ref spent, baseOnly: true)
        Swag.require(not mesh.levels[0].request.isValid() and traced.staged.count == 1)
        let proxy = traced.staged[0]
        Swag.require(proxy.sourceClaim.isValid() and proxy.sourceBytes == level.count)
        Swag.require(streaming.loader.state(request) == .Released)

        if iteration == 0
        {
            traced.awaitStaged()
            Swag.require(proxy.sourceReleased.isRaised() and streaming.loader.stats().stagingBytes == 0)
            Swag.require(proxy.extraOffset == view.vertices.count and proxy.triangles.count == view.indices.count / 3)
            let uv = proxy.vertices[proxy.extraOffset].position
            Swag.require(uv.x == 0.125 and uv.y == 0.25)
            Swag.require(expect traced.update(ref device))
        }
    }

    renderer.release()
    Swag.require(traced.staged.isEmpty() and not streaming.loader.stats().stagingBytes)
    expect renderer.upload(ref scene)
    Swag.require(traced.stats().proxies == 0)

    // The full ready delivery exceeds an eighth of this loader's staging budget.
    var limited = Streaming.Loader.create({stagingBudget: level.count * 4})
    let request = limited.request({source: ref source, resource: "wide level", size: level.count})
    limited.waitFor(request)
    let geometry = expect geometryOf(limited.data(request))
    traced.stage(0, geometry.view, 0, loader: ref limited, request: request)
    Swag.require(not traced.staged[0].sourceClaim.isValid())
    limited.release(request)
    traced.awaitStaged()
    Swag.require(traced.staged[0].triangles.count == view.indices.count / 3)
}

// A pending hierarchy does not prevent an independent proxy from becoming a traced blocker.
// When the worker finishes, its staged proxy can still enter the same scene.
#test
{
    var files           = documentFiles()
    let path            = writeSpheresDocument(ref files, 2, 1)
    let scene           = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.globalIllumination.enabled = true
    expect renderer.upload(ref scene)
    let traced = ref renderer.rayScene

    var gate: Sync.Event
    gate.init()
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    defer gate.signal()

    let small = sphereStreams(1)
    let view  = small.streams.view(small.indices.toSlice())
    traced.stage(0, view, 0)
    traced.awaitStaged()
    let held = traced.staged[0]
    held.work.submit(func|ref gate|()
    {
        gate.wait()
    },
                     executor: ref executor)

    var checked    = 0_u32
    let moreComing = func|ref checked|()->bool
    {
        checked += 1
        return false
    }

    let budget = StreamingFrameBudget{startNs: 10_000_000, frameNs: 16_000_000}
    Swag.require(not expect traced.update(gpu, moreComing, budget: budget))
    Swag.require(checked == 0, "an update without ready work scanned for incoming proxies")

    traced.stage(1, view, 0)
    traced.staged[1].work.wait()
    Swag.require(expect traced.update(gpu, moreComing, budget: budget))
    Swag.require(held.work.isPending() and traced.staged.count == 1 and traced.staged[0] == held)
    Swag.require(traced.entered.count == 1 and traced.entered[0] == 1 and traced.primitives[1].triangleCount > 0)

    gate.signal()
    held.work.wait()
    Swag.require(expect traced.update(gpu))
    Swag.require(traced.entered.count == 1 and traced.entered[0] == 0 and traced.primitives[0].triangleCount > 0)
    Swag.require(traced.staged.isEmpty() and traced.stagedTriangles == 0 and traced.stats().proxies == 2)
}

// Ready proxies enter the traced scene together after the coalescing interval. A primitive staged again
// is replaced, one withdrawn leaves, and once departed proxies hold as many triangles as the
// live ones the arrays are compacted, every live proxy keeping the same geometry. Nothing staged,
// nothing changes.
#test
{
    var files           = documentFiles()
    let path            = writeSpheresDocument(ref files, 4, 1)
    var scene           = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(ref device, {quality: .Reference})
    renderer.settings.globalIllumination.enabled = true
    expect renderer.upload(ref scene)
    let traced = ref renderer.rayScene
    Swag.require(traced.uploaded and traced.primitives.count == 4 and traced.stats().proxies == 0)
    Swag.require(not expect traced.update(gpu), "an update without staged proxies changed the scene")

    let small          = sphereStreams(1)
    let large          = sphereStreams(6)
    let smallTriangles = cast(u32, small.indices.count / 3)
    let largeTriangles = cast(u32, large.indices.count / 3)

    // Polling more frequently does not make the batch ready any sooner.
    const FrameNs = 16_000_000
    var window = StreamingFrameBudget{startNs: 10_000_000, frameNs: FrameNs}
    traced.stage(1, small.streams.view(small.indices.toSlice()), 0.2)
    traced.awaitStaged()
    let firstPoll = expect traced.update(gpu, budget: window)
    Swag.require(not firstPoll)
    traced.stage(0, small.streams.view(small.indices.toSlice()), 0.1)
    traced.awaitStaged()
    window.startNs += FrameNs - 1
    let early    = expect traced.update(gpu, budget: window)
    let repeated = expect traced.update(gpu, budget: window)
    Swag.require(not early and not repeated)
    window.startNs += 1
    let due = expect traced.update(gpu, budget: window)
    Swag.require(due)
    Swag.require(traced.entered.count == 2 and traced.left.count == 0)
    Swag.require(traced.entered[0] == 1 and traced.entered[1] == 0)
    Swag.require(traced.primitives[0].triangleCount == smallTriangles and traced.primitives[1].triangleCount == smallTriangles)
    Swag.require(traced.errors[0] == 0.1 and traced.errors[1] == 0.2 and traced.revision == 1)
    Swag.require(traced.stats().proxies == 2 and traced.stats().updates == 1)

    // A replacement with a costly placement pass groups more than one
    // frame of arrivals, but must flush immediately when no more are due.
    traced.placementNs = FrameNs
    traced.stage(2, large.streams.view(large.indices.toSlice()), 0)
    traced.awaitStaged()
    Swag.require(not expect traced.update(gpu, budget: window))
    window.startNs += FrameNs
    Swag.require(not expect traced.update(gpu, budget: window))
    Swag.require(expect traced.update(gpu, func||()->bool => false, budget: window))
    traced.placementNs = 0

    Swag.require(traced.entered.count == 1 and
                 traced.entered[0] == 2 and
                 traced.primitives[2].triangleCount == largeTriangles)

    // The geometry of primitive 0 as the triangles reach it, to compare after the compaction.
    func positionsOf(scene: *const RayScene, primitive: u32)->Array!{Vector3}
    {
        var result: #returntype
        let record = scene.primitives[primitive]
        for triangle in scene.triangles.toSlice()[record.firstTriangle until record.firstTriangle + record.triangleCount]
        {
            result.add([scene.vertices[triangle.a].position, scene.vertices[triangle.b].position, scene.vertices[triangle.c].position])
        }

        return result
    }

    let before = positionsOf(traced, 0)

    // A pending replacement leaves the old proxy traceable. Once ready, the old one leaves
    // and the new one enters in the same update.
    traced.stage(0, small.streams.view(small.indices.toSlice()), 0.3)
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

        Swag.require(not expect traced.update(gpu), "a pending replacement withdrew the old proxy")
        Swag.require(traced.errors[0] == 0.1 and traced.primitives[0].triangleCount == smallTriangles)
    }

    Swag.require(expect traced.update(gpu))

    Swag.require(traced.left.count == 1 and
                 traced.entered.count == 1 and
                 traced.errors[0] == 0.3 and
                 traced.stats().proxies == 3)
    Swag.require(traced.garbage == smallTriangles and traced.stats().compactions == 0)

    func linksOf(scene: *const RayScene, primitive: u32)->Array!{u32}
    {
        let span = scene.spans[primitive]
        let record = scene.primitives[primitive]
        var result: #returntype
        for node in scene.blasNodes.toSlice()[span.firstNode until span.firstNode + span.nodeCount]
        {
            result.add(node.first - (node.count ? record.firstTriangle : span.firstNode))
        }
        return result
    }

    // The large proxy leaves and the first inserted proxy moves forward in the compacted arrays.
    let firstNode = traced.spans[1].firstNode
    let links = linksOf(traced, 1)
    traced.withdraw(2)
    Swag.require(expect traced.update(gpu))

    Swag.require(traced.left.count == 1 and traced.left[0] == 2 and traced.primitives[2].triangleCount == 0)
    Swag.require(traced.stats().compactions == 1 and traced.garbage == 0 and traced.stats().proxies == 2)
    Swag.require(traced.triangles.count == traced.baseTriangles + smallTriangles * 2, "the compaction kept departed triangles")
    Swag.require(positionsOf(traced, 0).toSlice() == before.toSlice(), "the compaction changed a live proxy")
    Swag.require(traced.spans[1].firstNode > firstNode and linksOf(traced, 1).toSlice() == links.toSlice())
    for primitive in 2
    {
        let record = traced.primitives[primitive]
        let span   = traced.spans[primitive]
        for triangle in traced.triangles.toSlice()[record.firstTriangle until record.firstTriangle + record.triangleCount]
        {
            for vertex in [triangle.a, triangle.b, triangle.c]
            {
                Swag.require(vertex >= span.firstVertex and vertex < span.firstVertex + span.vertexCount)
            }
        }
    }

    // The last proxy on its way enters without waiting for its batch.
    traced.stage(3, small.streams.view(small.indices.toSlice()), 0)
    traced.awaitStaged()
    Swag.require(expect traced.update(gpu, func||()->bool => false), "the last proxy waited for its batch")
    Swag.require(traced.entered.count == 1 and traced.entered[0] == 3 and traced.stats().proxies == 3)

    // A staged proxy withdrawn before its update never enters.
    traced.stage(2, small.streams.view(small.indices.toSlice()), 0)
    traced.withdraw(2)
    Swag.require(traced.staged.count == 0 and not expect traced.update(gpu))
}

// A failed GPU publication leaves the same batch available for retry. A failed bottom
// level likewise stays pending without undoing entries that were already published.
#test
{
    var files           = documentFiles()
    let path            = writeSpheresDocument(ref files, 2, 1)
    let scene           = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings.emissiveLights = true
    expect renderer.upload(ref scene)
    let traced   = ref renderer.rayScene
    let hardware = ref renderer.rayStructures
    Swag.require(hardware.isBuilt())

    let proxy = sphereStreams(1)
    traced.stage(0, proxy.streams.view(proxy.indices.toSlice()), 0)
    traced.awaitStaged()
    let oldNodes      = traced.blasNodeArray.buffer
    let oldPrimitives = traced.primitiveArray.buffer
    device.bufferQuota = 0
    requireError(try traced.update(gpu, func||()->bool => false))
    Swag.require(traced.pendingUpload and traced.revision == 0)
    Swag.require(traced.blasNodeArray.buffer == oldNodes)
    Swag.require(traced.primitiveArray.buffer == oldPrimitives)
    let published = cast([*] const TracedPrimitive, device.contents[oldPrimitives.id - 1].toSlice().buffer)
    Swag.require(Swag.vecAll(published[0].publication == [0, 0]))

    traced.stage(1, proxy.streams.view(proxy.indices.toSlice()), 0)
    traced.awaitStaged()
    device.bufferQuota = Swag.U32.Max
    Swag.require(expect traced.update(gpu, func||()->bool => false))
    Swag.require(traced.entered.count == 1 and traced.entered[0] == 0 and traced.revision == 1)
    Swag.require(Swag.vecAll(traced.primitives[0].publication == [1, 0]))
    expect hardware.publishProxies(gpu, traced)
    Swag.require(hardware.bottoms[0].isValid())

    Swag.require(expect traced.update(gpu, func||()->bool => false))
    device.bufferQuota = 1
    requireError(try hardware.publishProxies(gpu, traced))
    Swag.require(hardware.pendingProxies)
    Swag.require(hardware.bottoms[0].isValid() and not hardware.proxyInputs[1].positions.isValid())
    device.bufferQuota = Swag.U32.Max
    expect renderer.updateTracedScene()
    let restored = ref renderer.rayStructures
    Swag.require(restored.bottoms[0].isValid() and restored.bottoms[1].isValid())
    Swag.require(not restored.pendingProxies and renderer.rayScene.revision == 2)
    Swag.require(Swag.vecAll(traced.primitives[0].publication == [1, 0]))
    Swag.require(Swag.vecAll(traced.primitives[1].publication == [2, 0]))
}

// Streamed primitives enter the traced scene through the proxy level the probe spacing gives
// them, scaled by their placement, whatever the camera: once it holds them, the
// views alone decide which levels stay resident, the instances carry the proxy's error in world units, and
// once every proxy entered the traced scene does not change as the camera turns and the drawn
// levels follow it. Without a traced scene, nothing of this runs.
#test
{
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeSpheresDocument(ref files, 2, 4)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    scene.nodes[1].scale = {2, 2, 2}
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    camera.distance    = 2000
    camera.sceneRadius = 2000

    const Spacing = 0.2_f32
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    renderer.settings.globalIllumination.enabled      = true
    renderer.settings.globalIllumination.probeSpacing = Spacing
    renderer.setMeshLevelFade(0)
    expect renderer.upload(ref scene)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().proxies == 2)

    let stats = renderer.meshStreamingStats()
    Swag.require(stats.cooked == 2 and stats.tracedUpdates >= 1 and stats.stagedProxies == 0)
    let scales: [2] f32 = [1, 2]
    var anyFiner        = false
    for index in 2
    {
        let streamed = ref (unwrap renderer.meshStreaming).meshes[index]
        let coarsest = cast(u32, streamed.levels.count - 1)
        let proxy    = proxyLevelOf(streamed.levels.toSlice(), 0.5 * Spacing / scales[index])
        Swag.require(streamed.proxy == proxy, "the proxy is not the level the probe spacing gives")
        Swag.require(streamed.traced and streamed.base() == coarsest, "the traced scene did not take over a proxy")
        Swag.require(renderer.rayScene.primitives[streamed.primitive].triangleCount == streamed.levels[proxy].indexCount / 3)
        Swag.require(renderer.rayScene.errors[streamed.primitive] == streamed.levels[proxy].error)
        anyFiner = anyFiner or proxy < coarsest
        for instance in renderer.rayScene.ordered where instance.primitive == streamed.primitive
        {
            Swag.require(Math.abs(instance.offset - streamed.levels[proxy].error * scales[index]) <= 1e-6 * scales[index])
        }
    }

    Swag.require(anyFiner, "the test needs a proxy finer than the coarsest level")
    Swag.require(stats.proxyBytes > 0)

    // Closer and turning: the drawn levels change, the traced scene does not.
    let revision = renderer.rayScene.revision
    let updates  = stats.tracedUpdates
    var orbit    = camera
    orbit.target      = {}
    orbit.distance    = 4
    orbit.sceneRadius = 20
    for _ in 12
    {
        orbit.orbit(Angle.fromDegrees(30), Angle.fromDegrees(0))
        expect renderer.render(ref world, orbit, target, {0, 0, 0, 1})
    }

    drawMeshesUntil(ref renderer, ref world, orbit, target, func(_: *Renderer)->bool => true)
    Swag.require(renderer.meshStreamingStats().drawnTriangles > stats.drawnTriangles, "the closer view drew no finer level")
    Swag.require(renderer.rayScene.revision == revision and renderer.meshStreamingStats().tracedUpdates == updates,
                 "the traced scene followed the camera")

    // No traced scene: no proxy, no fixed cost beyond the coarsest levels.
    var plain = expect Renderer.create(ref device, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    expect plain.upload(ref scene)
    drawMeshesUntil(ref plain, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 2)
    Swag.require(not plain.rayScene.uploaded and
                 plain.meshStreamingStats().proxies == 0 and
                 plain.meshStreamingStats().proxyBytes == 0)
    for streamed in (unwrap plain.meshStreaming).meshes
    {
        Swag.require(streamed.proxy == streamed.levels.count - 1)
    }
}

// Scheduling depends on elapsed work and the requested budget, including on an untimed queue.
#test
{
    var pace: ProxyBuildPace
    Swag.require(pace.admits(1, 100000, 500000) and not pace.admits(2, 200, 500000))

    pace.observe({count: 4, triangles: 400, elapsedNs: 500000, gpuTimed: true})
    Swag.require(pace.admits(4, 400, 500000) and not pace.admits(5, 500, 500000))
    Swag.require(pace.admits(16, 1600, 2000000) and not pace.admits(16, 1600, 1000000))
    Swag.require(not pace.admits(4, 1600, 500000))

    pace.observe({count: 4, triangles: 400, elapsedNs: 2000000, gpuTimed: true})
    Swag.require(pace.admits(4, 400, 2000000) and not pace.admits(5, 500, 2000000))
    pace.observe({count: 4, triangles: 400, elapsedNs: 8000000})
    Swag.require(pace.admits(4, 400, 2000000))

    var untimed: ProxyBuildPace
    untimed.observe({count: 2, triangles: 200, elapsedNs: 2000000})
    Swag.require(untimed.admits(2, 200, 2000000) and not untimed.admits(3, 300, 2000000))
}

// A batch that overruns reserves more time. Fitting work earns it back, while a single large
// build is allowed to finish without further restricting the batch.
#test
{
    const Budget = 2_000_000
    var pace: ProxyBuildPace
    pace.observe({count: 2, triangles: 200, budgetNs: Budget, elapsedNs: 1_000_000, gpuTimed: true})
    Swag.require(pace.estimateNs(4, 400) == Budget and pace.admits(4, 400, Budget))

    pace.observe({count: 4, triangles: 400, budgetNs: Budget, elapsedNs: 4_000_000, gpuTimed: true})
    let restricted = pace.admissionNs(Budget)
    Swag.require(restricted == Budget / 2 and not pace.admits(2, 200, Budget))

    pace.observe({count: 1, triangles: 100, budgetNs: Budget, elapsedNs: 3_000_000, gpuTimed: true})
    Swag.require(pace.admissionNs(Budget) == restricted and pace.admits(1, 100, Budget))

    pace.observe({count: 1, triangles: 100, budgetNs: Budget, elapsedNs: 1_000_000, gpuTimed: true})
    Swag.require(pace.admissionNs(Budget) > restricted and pace.admissionNs(Budget) < Budget)
}

// A blocked upload and an expensive ready build stay queued while fitting
// independent builds start. The next batch still gives priority to the oldest ready build.
#test
{
    var scene: RayTracingScene
    scene.proxyPace = {structureNs: 100, triangleNs: 1}
    scene.proxyInputs.resize(6)
    let costs = [10_u32, 100, 100_000, 200, 300, 100]
    for triangles, index in costs
    {
        let handle = AccelerationStructureHandle{index + 1}
        scene.proxyInputs[index].pending = handle
        scene.proxyBuilds.add({primitive: cast(u32, index), bottom: handle, triangles: triangles})
    }

    scene.proxyInputs[0].uploadSequence = 2
    scene.proxyInputs[5].uploadSequence = 1

    // A withdrawn generation is stale even when its replacement is ready in this batch.
    scene.proxyInputs[4].pending = {7}
    scene.proxyBuilds.add({primitive: 4, bottom: {7}, triangles: 300})
    let budget = StreamingFrameBudget{gpuNs: 2500}
    let ready  = func(sequence: u64)->bool => sequence <= 1

    // Removing entries is contingent on successful recording, so a failed submission
    // can release its temporary selection and make the same choice on retry.
    let first = scene.selectProxyBuilds(budget, ready)
    Swag.require(first.sample.count == 4 and first.sample.triangles == 700)
    Swag.require(scene.proxyBuilds.count == 7)
    scene.proxyBuilding.clear()
    let retry = scene.selectProxyBuilds(budget, ready)
    Swag.require(retry.sample.count == first.sample.count and retry.lookaheadMask == first.lookaheadMask)
    for expected, index in [2_u64, 4, 6, 7]
    {
        Swag.require(scene.proxyBuilding[index].bottom.id == expected)
    }

    scene.consumeProxyBuilds(retry)
    Swag.require(scene.proxyBuilds.count == 2 and scene.proxyBuilds[0].primitive == 0 and scene.proxyBuilds[1].primitive == 2)
    let next = scene.selectProxyBuilds(budget, ready)
    Swag.require(next.sample.count == 1 and scene.proxyBuilding[0].primitive == 2)
    scene.consumeProxyBuilds(next)
    Swag.require(scene.proxyBuilds.count == 1 and scene.proxyBuilds[0].primitive == 0)
    let completed = scene.selectProxyBuilds(budget, func(_: u64)->bool => true)
    Swag.require(completed.sample.count == 1 and scene.proxyBuilding[0].primitive == 0)
    scene.consumeProxyBuilds(completed)
    Swag.require(scene.proxyBuilds.isEmpty())
}

// A stalled head does not cause a scan of all pending uploads. The first ready
// job outside the window is considered as soon as the head is removed.
#test
{
    var scene: RayTracingScene
    const Last = RayTracingScene.ProxyLookahead
    scene.proxyInputs.resize(Last + 1)
    for index in Last + 1
    {
        let handle = AccelerationStructureHandle{index + 1}
        scene.proxyInputs[index].pending = handle
        scene.proxyInputs[index].uploadSequence = index == Last ? 0 : 1
        scene.proxyBuilds.add({primitive: cast(u32, index), bottom: handle, triangles: 1})
    }

    let ready = func(sequence: u64)->bool => sequence == 0
    let blocked = scene.selectProxyBuilds({}, ready)
    Swag.require(blocked.sample.count == 0 and scene.proxyBuilds.count == Last + 1)
    scene.proxyBuilds.removeAtOrdered(0)
    let inRange = scene.selectProxyBuilds({}, ready)
    Swag.require(inRange.sample.count == 1 and scene.proxyBuilding[0].primitive == Last)
    scene.consumeProxyBuilds(inRange)
    Swag.require(scene.proxyBuilds.count == Last - 1 and scene.proxyBuilds.back().primitive == Last - 1)
}

// A scene that streams does not build the hierarchy of a large decoded surface while its first frame
// waits: the surface enters the traced scene later, with the geometry an immediate upload gives it. A small
// one, and one that emits light, are traced at once.
#test
{
    const Side = 46_u32
    var scene = texturedSquare({})
    scene.materials[0].setTexture(.BaseColor, {})
    let sheet = ref scene.meshes[0].primitives[0]
    let small = deref sheet
    deref sheet = {material: 0}
    for row in Side + 1
    {
        for column in Side + 1
        {
            sheet.positions.add({cast(f32, column), 0, cast(f32, row)})
            sheet.normals.add({0, 1, 0})
        }
    }

    for row in Side
    {
        for column in Side
        {
            let corner = row * (Side + 1) + column
            sheet.indices.add([corner, corner + Side + 1, corner + 1, corner + 1, corner + Side + 1, corner + Side + 2])
        }
    }

    scene.meshes[0].primitives.add(small)
    for glowing in [false, true]
    {
        scene.materials[0].unlit    = false
        scene.materials[0].emissive = glowing ? {1, 1, 1} : {}
        var device: RecordingDevice
        let gpu: IDevice = ref device
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        renderer.settings.globalIllumination.enabled = true
        expect renderer.upload(ref scene)
        let traced = ref renderer.rayScene
        let whole  = traced.primitives[0].triangleCount
        let span   = traced.spans[0]
        var vertices: Array!{TracedVertex}
        vertices.add(traced.vertices.toSlice()[span.firstVertex until span.firstVertex + span.vertexCount])
        Swag.require(whole == Side * Side * 2)

        expect traced.upload(gpu, ref scene, ref renderer, later: true)
        Swag.require(traced.primitives[1].triangleCount == cast(u32, small.triangleCount()))
        if glowing
        {
            Swag.require(traced.staged.isEmpty() and traced.primitives[0].triangleCount == whole)
            continue
        }

        Swag.require(traced.staged.count == 1 and traced.primitives[0].triangleCount == 0)
        traced.awaitStaged()
        Swag.require(expect traced.update(gpu))
        let entered = traced.spans[0]
        Swag.require(traced.staged.isEmpty() and traced.primitives[0].triangleCount == whole)
        Swag.require(entered.streamed and entered.vertexCount == span.vertexCount and entered.nodeCount == span.nodeCount)
        for index in span.vertexCount
        {
            Swag.require(traced.vertices[entered.firstVertex + index].position == vertices[index].position)
        }
    }
}
