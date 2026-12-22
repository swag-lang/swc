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
            let released = expect outside.waitFor(Time.Duration.fromMilliseconds(5000))
            Swag.require(released)
        },
                          executor: ref scheduler.executor)
        let busy = expect entered.waitFor(Time.Duration.fromMilliseconds(5000))
        Swag.require(busy)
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
    for 3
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
    Swag.require(mesh.levels[0].request.isValid() and mesh.levels[1].request.isValid())
}
