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
    next:     u64
    dropped:  u32     // Raised by the owner that waits for the worker: the rest of `batch` is not prepared.
    prepared: u32     // Headers of `batch` that the worker has finished, which the frame adopts while the others follow.
}

impl MeshHeaderQueue
{
    mtd clear()
    {
        Swag.atomicStore(ref .dropped, 1)
        .work.wait()
        Swag.atomicStore(ref .dropped, 0)
        for header in .batch
        {
            Memory.delete(header.pack)
        }

        .batch.clear()
        .waiting.clear()
        .next     = 0
        .prepared = 0
    }

    // Installs the prepared headers. The frame then publishes their hierarchies at once, which costs far more than installing them:
    // one goes in at least, and the others as long as the time measured for the last ones says that `budget` has room for them.
    mtd publish(streaming: *MeshStreaming, budget: StreamingFrameBudget)
        where streaming keeps me
        where ends streaming
    {
        let prepared = Swag.atomicLoad(ref .prepared)
        var clusters = 0_u64
        while .next < prepared
        {
            let header = ref .batch[.next]
            let total  = clusters + header.clusters.clusters.count
            if clusters and budget.clock.isRunning() and
               (streaming.headerClusterNs <= 0 or not budget.hasRoom(cast(f64, total) * streaming.headerClusterNs / 1000))
            {
                break
            }

            clusters = total
            .next    += 1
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
            .next     = 0
            .prepared = 0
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
                    if not Swag.atomicLoad(ref queue.dropped)
                    {
                        let files = cache ? cache.packFiles(header.path, source) : source
                        header.prepare(loader, files)
                    }

                    loader.release(header.request)
                    discard Swag.atomicAdd(ref queue.prepared, 1)
                }
            },
                         executor: ref .executor)
        }
    }
}
