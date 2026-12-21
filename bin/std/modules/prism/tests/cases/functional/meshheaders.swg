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
    defer Memory.delete(streaming)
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

    streaming.meshes[0].preparingHead = stale
    streaming.meshes[1].preparingHead = live
    queue.waiting.add(MeshPackHeader{mesh: 0, request: stale})
    queue.waiting.add(MeshPackHeader{mesh: 1, request: live})
    queue.dispatch(streaming, ref scheduler)
    Swag.require(queue.waiting.count == 2)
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
