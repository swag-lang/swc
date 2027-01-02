#global private

using Core

// A header superseded while a worker is occupied releases its ready prefix before the next
// batch. The live header still reaches the worker and asks for the rest of the index.
#test
{
    var writer = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), 0)
    let parts: [1] [..] const u8 = ["mesh"]
    writer.add(cast(u32, CookedSection.MeshBuffers), MeshCook.Resource, parts)
    let bytes    = writer.finish()
    let expected = expect Streaming.Pack.Index.indexSize(bytes.toSlice())
    let prefix   = bytes.toSlice()[until Streaming.Pack.HeaderSize]
    Swag.require(expected > prefix.count)
    var files: Streaming.MemorySource
    files.add("old", prefix)
    files.add("live", prefix)

    var scheduler: StreamingScheduler
    scheduler.executor.start()
    defer scheduler.executor.close()
    let streaming = MeshStreaming.create(null, false, ref scheduler)
    defer MeshStreaming.close(streaming)
    streaming.meshes.resize(2)
    let stale = streaming.loader.request({source: ref files, resource: "old", size: prefix.count})
    let live  = streaming.loader.request({source: ref files, resource: "live", size: prefix.count})
    streaming.loader.waitFor(stale)
    streaming.loader.waitFor(live)
    Swag.require(streaming.loader.state(stale) == .Ready and streaming.loader.state(live) == .Ready)

    var entered = Sync.Event.create()
    var resume  = Sync.Event.create()
    let queue   = ref (unwrap streaming.planner).headers
    defer
    {
        resume.signal()
        queue.work.wait()
    }

    // An executor has no thread under the JIT and runs its work inside the submission, so no
    // worker can be occupied there: the header is then superseded before the first batch.
    let occupied = scheduler.executor.isStarted()
    if occupied
    {
        let inside  = ref entered
        let outside = ref resume
        queue.work.submit(func|inside, outside|()
        {
            inside.signal()
            outside.wait()
        },
                          executor: ref scheduler.executor)
        entered.wait()
    }

    streaming.meshes[0].preparingHead = stale
    streaming.meshes[1].preparingHead = live
    queue.waiting.add(MeshPackHeader{mesh: 0, request: stale})
    queue.waiting.add(MeshPackHeader{mesh: 1, request: live})
    if occupied
    {
        queue.dispatch(streaming, ref scheduler)
        Swag.require(queue.waiting.count == 2)
    }

    streaming.meshes[0].preparingHead = {}
    resume.signal()
    queue.work.wait()

    queue.dispatch(streaming, ref scheduler)
    queue.work.wait()
    Swag.require(queue.batch.count == 1 and queue.batch[0].request == live)
    Swag.require(queue.batch[0].prefixSize == expected)
    Swag.require(streaming.loader.state(stale) == .Released and streaming.loader.state(live) == .Released)
    Swag.require(streaming.loader.stats().stagingBytes == 0)
}

// The header worker prepares the hierarchy before the renderer adopts the topology.
#test
{
    var inputs = documentFiles()
    let path = writeWavesDocument(ref inputs, 48, 0.1)
    let scene = expect Scene.load(path.toString())
    let primitive = ref scene.meshes[0].primitives[0]
    let streams = GeometryStreams.build(primitive)
    let geometry = streams.view(primitive.indices.toSlice())
    let cooked = MeshPageCook.build(primitive, geometryHead(primitive, streams), geometry)
    let cook = MeshCook{paged: true}
    var writer = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), cook.key.value64())
    MeshPageCook.writeDag(ref writer, cooked)
    let bytes = writer.finish()
    var files: Streaming.MemorySource
    files.add("clusters", bytes.toSlice())

    var scheduler: StreamingScheduler
    let streaming = MeshStreaming.create(null, false, ref scheduler)
    defer MeshStreaming.close(streaming)
    streaming.meshes.resize(1)
    let mesh = ref streaming.meshes[0]
    mesh.cook = cook
    mesh.eagerIndices = cast(u32, primitive.indices.count)
    mesh.head = streaming.loader.request({source: ref files, resource: "clusters", size: bytes.count})
    streaming.loader.waitFor(mesh.head)

    streaming.readHeader(0)
    let queue = ref streaming.planner!.headers
    queue.dispatch(streaming, ref scheduler)
    queue.work.wait()
    Swag.require(queue.batch.count == 1 and queue.batch[0].pack != null)
    let prepared = ref queue.batch[0].clusters
    Swag.require(not prepared.isEmpty())
    let uncached = readMeshClusters(queue.batch[0].pack!.packIndex(), mesh.eagerIndices)
    let cachedDags: [1] *const MeshClusterDag = [prepared]
    let uncachedDags: [1] *const MeshClusterDag = [ref uncached]
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var cachedTables, uncachedTables: ClusterCutTables
    defer cachedTables.release(gpu)
    defer uncachedTables.release(gpu)
    expect cachedTables.build(gpu, cachedDags)
    expect uncachedTables.build(gpu, uncachedDags)
    let cachedWords = device.contents[cachedTables.tables.buffer.id - 1].toSlice()
    let uncachedWords = device.contents[uncachedTables.tables.buffer.id - 1].toSlice()
    Swag.require(Slice.equals(cachedWords, uncachedWords))
}

// Filling an empty slot appends its hierarchy within the reserved bindings.
// A refused header write leaves old topology intact and forces a complete retry.
#test
{
    const Existing = 8_u32
    var dag: MeshClusterDag
    dag.groups.add({childCount: 1})
    dag.clusters.add({source: MeshPageCook.NoGroup, indexCount: 3, resident: true, place: {chunk: 0}})
    var empty: MeshClusterDag
    var dags: Array!{*const MeshClusterDag}
    for _ in Existing
    {
        dags.add(ref dag)
    }

    dags.add(ref empty)

    var streaming: MeshStreaming
    streaming.meshes.resize(dags.count)
    streaming.meshes[Existing].clusters = dag
    streaming.clusterRevision = 2
    streaming.newClusterHeaders.add(Existing)
    for refuseHeader in [false, true]
    {
        var device: RecordingDevice
        let gpu: IDevice = ref device
        var tables: ClusterCutTables
        defer tables.release(gpu)
        expect tables.build(gpu, dags.toSlice())
        tables.revision = 1

        let topology = tables.tables.buffer
        let residency = tables.residency.buffer
        let headerSize = tables.headers.count * #sizeof(u32)
        let prefixSize = tables.topologyWords * #sizeof(u32)
        let original   = tables.meshes[0]
        var saved: Array!{u8}
        saved.add(device.contents[topology.id - 1].toSlice()[until prefixSize])
        let prior = device.bufferWrites.count
        if refuseHeader
        {
            device.refusedWriteSize = ClusterCutTables.MeshWords * #sizeof(u32)
            requireError(try tables.appendHeaders(gpu, ref streaming), GpuMemoryBudgetError)
            Swag.require(tables.meshes.isEmpty())
            Swag.require(device.contents[topology.id - 1].toSlice()[until prefixSize] == saved.toSlice())

            device.refusedWriteSize = 0
            var retry = dags
            retry[Existing] = ref streaming.meshes[Existing].clusters
            expect tables.build(gpu, retry.toSlice())
            Swag.require(tables.meshes[Existing].clusterCount == 1)
            continue
        }

        Swag.require(expect tables.appendHeaders(gpu, ref streaming))
        Swag.require(tables.tables.buffer == topology and tables.residency.buffer == residency)
        Swag.require(tables.meshes[0].groups == original.groups and tables.meshes[0].residency == original.residency)
        Swag.require(tables.meshes[Existing].clusterCount == 1 and tables.isResident(Existing, 0))
        Swag.require(device.contents[topology.id - 1].toSlice()[headerSize until prefixSize] == saved.toSlice()[headerSize until prefixSize])
        let writes = device.bufferWrites.toSlice()[prior until device.bufferWrites.count]
        Swag.require(writes.count == 3 and writes[0].buffer == residency.id and writes[0].offset == Existing * 4 * #sizeof(u32))
        Swag.require(writes[1].buffer == topology.id and writes[1].offset == prefixSize)
        Swag.require(writes[2].buffer == topology.id and writes[2].offset == Existing * ClusterCutTables.MeshWords * #sizeof(u32))
    }
}

// The last header can be outside the next 64 entries visited for demand.
#test
{
    var writer = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), 0)
    let parts: [1] [..] const u8 = ["mesh"]
    writer.add(cast(u32, CookedSection.MeshBuffers), MeshCook.Resource, parts)
    let bytes = writer.finish()
    var files: Streaming.MemorySource
    files.add("last", bytes.toSlice())
    let index     = expect Streaming.Pack.Index.parse(bytes.toSlice())
    let streaming = MeshStreaming.create(null, false)
    defer MeshStreaming.close(streaming)
    streaming.meshes.resize(65)
    let mesh = ref streaming.meshes[64]
    mesh.stage = .Header
    var header = MeshPackHeader{mesh: 64}
    let pack   = Memory.new!{Streaming.Pack.Source}()
    pack.open(index, "last", ref files, localCook: false, directLocalRead: false)
    header.pack     = pack
    mesh.proxyBound = 0
    for _ in 3
    {
        header.levels.add({part: index.part(index.find(MeshCook.Resource), 0), indexCount: 3, bytes: 4})
    }

    streaming.installHeader(ref header)
    Swag.require(mesh.target == 0 and
                 not mesh.levels[0].request.isValid() and
                 not mesh.levels[1].request.isValid())
    let request = mesh.levels[2].request
    Swag.require(request.isValid())
    streaming.loader.waitFor(request)
    Swag.require(cast(string, streaming.loader.data(request)) == "mesh")
    streaming.followDemandOf(64)
    Swag.require(not mesh.levels[0].request.isValid() and not mesh.levels[1].request.isValid())
    mesh.resident = 2
    streaming.followDemandOf(64)
    Swag.require(not mesh.levels[0].request.isValid() and mesh.levels[1].request.isValid())
    streaming.loader.waitFor(mesh.levels[1].request)
    mesh.resident = 1
    streaming.followDemandOf(64)
    Swag.require(mesh.levels[0].request.isValid())
}

// A scene gives up its loads without waiting for the one a worker is decoding. The streaming that
// takes its place goes on with its revisions.
#test
{
    // Without threads, a request decodes before it returns: no load is ever in flight.
    if Swag.jit()
    {
        return
    }

    var scheduler: StreamingScheduler
    scheduler.executor.start()
    defer scheduler.executor.close()
    let bytes: [4] u8 = [1, 2, 3, 4]
    var files: Streaming.MemorySource
    files.add("mesh", bytes)
    let streaming = MeshStreaming.create(null, false, ref scheduler)
    defer MeshStreaming.close(streaming)
    streaming.plans           = 7
    streaming.clusterRevision = 3
    streaming.clusterActivity = 5

    var entered = Sync.Event.create()
    var resume  = Sync.Event.create()
    defer resume.signal()
    let inside  = ref entered
    let outside = ref resume
    discard streaming.loader.request({source: ref files, resource: "mesh", size: bytes.count,
                                      decode: func|inside, outside|(_: *Streaming.DecodeContext) fail
                                      {
                                          inside.signal()
                                          outside.wait()
                                      }})
    entered.wait()
    streaming.retire()
    Swag.require(not streaming.retirement.isDone())

    let next = MeshStreaming.create(null, false, ref scheduler)
    defer MeshStreaming.close(next)
    next.succeed(streaming)
    Swag.require(next.plans == 7 and next.clusterRevision == 4 and next.clusterActivity == 6)

    resume.signal()
    streaming.retirement.wait()
    Swag.require(streaming.loader.isDrained() and not streaming.planner)
}
