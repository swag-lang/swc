#global private

using Core

// Counts the reads the loader starts.
struct CountedReads
{
    memory: Streaming.MemorySource
    count:  u32
}

impl Streaming.ISource for CountedReads
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Streaming.Read), completions: *Streaming.CompletionQueue)
    {
        .count += cast(u32, reads.count)
        let memory: Streaming.ISource = ref .memory
        memory.submit(reads, completions)
    }
}

// Pausing a paged mesh cancels its clusters together: memory that one of them gives back does not
// start the read of another that is about to be cancelled, while other work waiting for it starts.
#test
{
    if Swag.jit()
    {
        return
    }

    let bytes = "0123456789abcdef"
    for waiting in [false, true]
    {
        var source: CountedReads
        source.memory.add("clusters", bytes)
        let streaming = MeshStreaming.create(null, false)
        defer MeshStreaming.close(streaming)
        streaming.loader = Streaming.Loader.create({stagingBudget: 4})
        streaming.meshes.add({})
        let clusters = ref streaming.meshes[0].clusters.clusters
        clusters.resize(9)
        for index in 4
        {
            clusters[index * 2 + 1].request = streaming.loader.request({source: ref source, resource: "clusters", offset: index * 4, size: 4, priority: 4 - cast(f32, index)})
        }

        var other: Streaming.Request
        if waiting
        {
            other = streaming.loader.request({source: ref source, resource: "clusters", offset: 1, size: 4, priority: -1})
        }

        let first = clusters[1].request
        streaming.loader.waitFor(first)
        Swag.require(streaming.loader.state(first) == .Ready and
                     streaming.loader.stats().queued == (waiting ? 4_u32 : 3) and
                     source.count == 1)
        streaming.stop(0)
        Swag.require(source.count == (waiting ? 2_u32 : 1), "stopping the mesh started one of its own reads")
        for cluster in clusters
        {
            Swag.require(not cluster.request.isValid())
        }

        if waiting
        {
            streaming.loader.waitFor(other)
            Swag.require(streaming.loader.state(other) == .Ready)
            streaming.loader.release(other)
        }

        Swag.require(streaming.loader.isIdle() and streaming.loader.stats().stagingBytes == 0)
    }
}
