#global internal

using Core

// A prefix held by a loader request, with the layout and source it prepares for publication.
struct MeshPackHeader
{
    mesh:       u32
    request:    Streaming.Request
    path:       String
    localCook:  bool
    cook:       MeshCook
    indexCount: u32
    prefixSize: u64
    pack:       maybe *Streaming.Pack.Source
    clusters:   MeshClusterDag
    cutsOnGpu:  bool                // Whether the GPU cuts the hierarchy, and wants its packed topology.
    topology:   ClusterTopology
    levels:     Array!{StreamedMeshLevel}
}

impl MeshPackHeader
{
    mtd prepare(loader: *Streaming.Loader, source: Streaming.ISource)
    {
        let data = loader.data(.request)
        let size = catch Streaming.Pack.Index.indexSize(data) orelse 0
        if size > data.count
        {
            .prefixSize = size
            return
        }

        let index = catch Streaming.Pack.Index.parse(data)
        {
            return
        }
        if index.producer != MeshCook.cooker().producer() or index.key != .cook.key.value64()
        {
            return
        }

        let resource = index.find(MeshCook.Resource)
        if .cook.paged and resource == Streaming.Pack.NoResource
        {
            .clusters = readMeshClusters(ref index, .indexCount)
            if .clusters.isEmpty()
            {
                return
            }

            for level in ClusterLevel.levelsOf(.clusters.groups.toSlice(), .clusters.clusters.toSlice())
            {
                .levels.add({threshold: level.threshold, error: level.error, indexCount: level.indexCount, bytes: level.bytes})
            }
        }
        else
        {
            if resource == Streaming.Pack.NoResource or index.resourceKind(resource) != cast(u32, CookedSection.MeshBuffers)
            {
                return
            }

            let levels = MeshCook.levelsOf(index.descriptor(resource))
            if not levels.count or index.partCount(resource) != levels.count
            {
                return
            }

            // The file lists its parts coarsest first, at the sizes given by the descriptor.
            for reverse in levels.count
            {
                let part  = cast(u32, levels.count - 1 - reverse)
                let info  = levels[part]
                let range = index.part(resource, part)
                if range.size != info.bytes or not info.indexCount
                {
                    return
                }

                .levels.add({part: range, error: info.error, indexCount: info.indexCount, bytes: range.size})
            }
        }

        if .cutsOnGpu and not .clusters.isEmpty()
        {
            .topology = ClusterCutTables.packTopology(ref .clusters)
        }

        .pack = Memory.new!{Streaming.Pack.Source}()
        .pack.open(index, .path.toString(), source, localCook: .localCook, directLocalRead: false)
    }
}

// Header bytes and their expensive validation remain with the loader until a worker has
// prepared a source. The frame only adopts results that still match a live request.
#[Swag.NoCopy]
struct MeshHeaderQueue
{
    work:     Swag.Work
    executor: Swag.Executor
    waiting:  Array!{MeshPackHeader}
    batch:    Array!{MeshPackHeader}
    deferred: Deque!{Streaming.Request}
    next:     u64
}

impl MeshHeaderQueue
{
    // Headers that wait for a target frame, in proportion for a longer one.
    const FrameHeaders = 64_u64

    mtd clear()
    {
        .work.wait()
        for header in .batch
        {
            Memory.delete(header.pack)
        }

        .batch.clear()
        .waiting.clear()
        .deferred.clear()
        .next = 0
    }

    mtd publish(streaming: *MeshStreaming, clock: Time.Stopwatch)
        where streaming keeps me
        where ends streaming
    {
        if .work.isPending()
        {
            return
        }

        while .next < .batch.count and clock.elapsedMicroseconds() < streaming.slice(850)
        {
            let header = ref .batch[.next]
            .next += 1
            let mesh = ref streaming.meshes[header.mesh]
            if mesh.preparingHead == header.request
            {
                mesh.preparingHead = {}
                streaming.installHeader(header)
            }

            if let unused = header.pack
            {
                streaming.retiredPacks.add(unused)
                header.pack = null
            }
        }
    }

    mtd dispatch(streaming: *MeshStreaming, scheduler: *StreamingScheduler)
    {
        if not .work.isPending() and .next == .batch.count and not .waiting.isEmpty()
        {
            .batch.clear()
            .next = 0
            for ref header in .waiting
            {
                if streaming.meshes[header.mesh].preparingHead == header.request
                {
                    .batch.add(#move deref header)
                }
                else
                {
                    streaming.loader.release(header.request)
                }
            }

            .waiting.clear()
            if .batch.isEmpty()
            {
                return
            }

            let queue  = me
            let loader = ref streaming.loader
            let source: Streaming.ISource = streaming.source
            let cache = streaming.cache
            .work.submit(func|queue, loader, source, scheduler, cache|()
            {
                let span = scheduler.beginWork("Prepare streamed mesh headers")
                defer span.finish()
                for ref header in queue.batch
                {
                    let files = cache ? cache.packFiles(header.path, source) : source
                    header.prepare(loader, files)
                    loader.release(header.request)
                }
            },
                         executor: ref .executor)
        }
    }
}
