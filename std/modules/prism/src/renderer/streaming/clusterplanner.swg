#global internal

using Core

struct ClusterPlanEntry
{
    load:      MeshClusterLoad
    chunk:     u32 = ClusterPagePool.NoChunk
    bytes:     u64
    resident:  bool
    needsDrop: bool     // A resident page, pending read or submitted upload.
    needsRoot: bool
    rank:      u32
    rootPages: u32      // Number of pages in the root group, or zero for a detail page.
}

struct ClusterRootPlan
{
    bytes:   u64
    needed:  u32
    present: u32
    fresh:   bool
    tried:   bool
    kept:    bool
}

impl ClusterRootPlan
{
    mtd admit(remaining: *u64)->bool
    {
        if not .tried
        {
            .tried = true
            .kept  = .present == .needed and .bytes != Swag.U64.Max and .bytes <= deref remaining
            if .kept
            {
                deref remaining -= .bytes
            }
        }

        return .kept
    }
}

// How much coarser than their setting the virtual shadow maps cut their casters, so that what they
// ask for fits the page pool.
//
// A level whose clusters do not fit never completes: each part that arrives makes its pages stale,
// they ask for the whole again, and the pool trades one level for the next at each plan. The error
// that a page allows follows the measured demand instead, by powers of two.
struct ClusterShadowScale
{
    scale:   f32 = 1
    changed: u32     // Plan of the last change, or the start of the window that `peak` covers.
    peak:    u64     // Most bytes that a plan of the window asked for.
}

impl ClusterShadowScale
{
    // Past it, the silhouette of a caster leaves the reach of the shadow filter.
    const Largest = 8_f32

    // Takes the bytes `asked` by the views of plan `plan`, whose clusters may take `room` bytes. The
    // demand of a frame comes `latency` plans later: until then it still follows the former scale.
    mtd observe(asked, room: u64, plan, latency: u32)
    {
        if not room or plan - .changed < latency
        {
            return
        }

        .peak = Math.max(.peak, asked)
        if asked > room
        {
            .peak    = 0
            .changed = plan
            .scale   = Math.min(.scale * 2, Largest)
            return
        }

        if plan - .changed < MeshStreaming.RetainedPlans
        {
            return
        }

        // Half the error takes at most four times as many clusters, one for each part of a texel.
        // Every level had the window to ask for its own.
        if .scale > 1 and .peak <= room / 4
        {
            .scale /= 2
        }

        .peak    = 0
        .changed = plan
    }
}

func eligibleCluster(mesh: *const StreamedMesh, cluster: *const MeshCluster)->bool
{
    return mesh.stage != .Dormant and mesh.pack and not mesh.clustersFailed and
           (mesh.priority > 0 or cluster.resident)
}

// The pool reserves whole aligned runs, not just the payload bytes charged to mesh admission.
// A resident page can occupy the shorter final run of a chunk, so use its actual run then.
func clusterRunBytes(cluster: *const MeshCluster)->u64
{
    if cluster.resident or cluster.uploadSequence
    {
        return cast(u64, cluster.place.words.count) * 4
    }

    let bytes = cluster.poolBytes()
    let unit  = cast(u64, ClusterPagePool.PageUnit) * 4
    return bytes + (unit - bytes % unit) % unit
}

func captureCluster(load: MeshClusterLoad, mesh: *const StreamedMesh, cluster: *const MeshCluster)->ClusterPlanEntry
{
    let dag = ref mesh.clusters
    let needsRoot = not dag.isEmpty()
    let rootPages = needsRoot and cluster.group == dag.root() ? dag.groups[cluster.group].childCount : 0_u32
    let eligible = eligibleCluster(mesh, cluster)
    return {load: load, chunk: cluster.place.chunk, bytes: eligible ? clusterRunBytes(cluster) : Swag.U64.Max, resident: cluster.resident,
            needsDrop: cluster.holdsResources(), needsRoot: needsRoot,
            rank: eligible ? ~orderedBits(load.priority) : Swag.U32.Max, rootPages: rootPages}
}

// A page on its way to the pool, published once the device reaches `sequence`.
struct ClusterUpload
{
    load:     MeshClusterLoad
    sequence: u64
}

// The time that the steps of a plan share in a frame. Each one can take half of what the steps before it left: none starves the
// next ones, and together they never take more than the share of the frame, above their minimum.
struct ClusterStepTime
{
    clock: Time.Stopwatch
    total: u64     // Microseconds.
}

impl ClusterStepTime
{
    func start(frame: StreamingFrameBudget)->ClusterStepTime
    {
        var result = ClusterStepTime{total: frame.share(ClusterPlanner.StepShare, ClusterPlanner.MinStepMicros)}
        result.clock.start()
        return result
    }

    // Returns the microseconds that the step about to start can take.
    mtd const next()->u64
    {
        let spent = cast(u64, .clock.elapsedMicroseconds())
        return Math.max(ClusterPlanner.MinStepMicros, (.total - Math.min(.total, spent)) / 2)
    }
}

#[Swag.NoCopy]
struct ClusterPlanner
{
    work:     Swag.Work
    entries:  Array!{ClusterPlanEntry}
    order:    Array!{u64}
    roots:    HashTable!{u32, ClusterRootPlan}
    retired:  Array!{u64}
    closed:   Array!{bool}     // Chunks that the pool gives back, by number; none when it fits.
    poolLimit: u64
    poolCommitted: u64
    room:     u64
    budget:   u64
    used:     u64
    asked:    u64      // Bytes of the clusters that the views of the plan ask for, resident or not.
    measured: bool     // Whether [[ClusterShadowScale.observe]] took them.
    running:  bool
    kept:     u64
    drop:     u64
    urgent:   u64     // End in `order` of the drops that precede every load of the plan.
    raise:    u64
    reads:    Deque!{MeshClusterLoad}     // Pages asked of the loader and not uploaded yet, in the order of the plan.
    uploads:  Deque!{ClusterUpload}     // Pages whose copy was recorded, oldest first.

    // Capture belongs to the device thread. Rollover gives an unfinished capture
    // ownership of its old demand before the next frame can alter it.
    captureCount:    u64
    captureBatch:    u32
    captureActivity: u64
    captureSerial:   u32
    captureDirty:    bool
    capturedBytes:   u64
    frozenDemand:    Array!{MeshClusterLoad}
}

impl ClusterPlanner
{
    // Entries a capture reserves on a worker above this count, and takes per call when nothing measures its time.
    const CapturePages      = 8192_u64
    const SmallCapturePages = 1024_u64

    // Share of the measured frame that the steps of a plan can take together, and the time that each one always gets, in
    // microseconds. No step counts pages: how many fit in that time depends on the machine.
    const StepShare     = 0.2
    const MinStepMicros = 750_u64

    mtd pending(activity: u64)->bool
    {
        return .captureCount != 0 or
               (.running and .captureActivity == activity and
                (.work.isPending() or .drop != .order.count or .raise < .kept))
    }

    // Returns whether the last plan still has pages to read or publish. A settled plan is captured again for as long as frames
    // come, so the capture alone tells nothing.
    mtd const hasLoads()->bool => .kept != 0 or not .uploads.isEmpty()

    mtd freezeDemand(demand: *Array!{MeshClusterLoad}, batch: u32)
        where ends demand
        where ends .frozenDemand
    {
        if .captureCount and .captureBatch == batch and .frozenDemand.isEmpty()
        {
            swap(demand, ref .frozenDemand)
        }
    }

    mtd clearCapture()
    {
        .frozenDemand.clear()
        .captureCount  = 0
        .captureDirty  = false
        .capturedBytes = 0
    }

    // Charges to the capture in progress a page that took its room in the pool after its entry was captured.
    mtd chargeCaptured(cluster: *const MeshCluster)
    {
        if .captureCount and cluster.captureSerial == .captureSerial and (cluster.resident or cluster.uploadSequence)
        {
            .capturedBytes += cluster.place.bytes
        }
    }

    mtd retireCaptured(cluster: *MeshCluster)
    {
        if not .captureCount or cluster.captureSerial != .captureSerial
        {
            return
        }

        // A retirement between capture slices changes both the candidate costs
        // and the share of the renderer's memory that belongs to the captured cut.
        if cluster.resident or cluster.uploadSequence
        {
            .capturedBytes -= cluster.place.bytes
        }

        let entry = ref .entries[cluster.captureIndex]
        entry.chunk     = ClusterPagePool.NoChunk
        entry.bytes     = Swag.U64.Max
        entry.rank      = Swag.U32.Max
        entry.resident  = false
        entry.needsDrop = false
        cluster.captureSerial = 0
    }

    mtd capture(streaming: *MeshStreaming, slice: u64)
    {
        let demands = .frozenDemand.isEmpty() ? streaming.clusterDemand.toSlice() : .frozenDemand.toSlice()
        let stop = streaming.untimed ? Math.min(.captureCount, .entries.count + CapturePages) : .captureCount
        let small = .captureCount <= SmallCapturePages
        var clock: Time.Stopwatch
        if not streaming.untimed
        {
            clock.start()
        }

        while .entries.count < stop and (small or clock.elapsedMicroseconds() < slice)
        {
            // Check the deadline between short ranges to keep clock reads out of the hot loop.
            let first = .entries.count
            let last = Math.min(stop, first + 64)
            .entries.resize(last)
            for index in first until last
            {
                let load = demands[index]
                let mesh = ref streaming.meshes[load.mesh]
                let cluster = ref mesh.clusters.clusters[load.cluster]
                if cluster.resident or cluster.uploadSequence
                {
                    .capturedBytes += cluster.place.bytes
                }

                let entry = captureCluster(load, mesh, cluster)
                if entry.needsDrop
                {
                    cluster.captureSerial = .captureSerial
                    cluster.captureIndex  = cast(u32, index)
                }

                .entries[index] = entry
            }
        }
    }

    mtd capturePool(pool: *ClusterPagePool, limit: u64)
    {
        .poolLimit     = limit
        .poolCommitted = pool.committedBytes
        .closed.clear()
        if limit and pool.fit(limit)
        {
            .closed.reserve(pool.chunks.count)
            for chunk in pool.chunks
            {
                .closed.add(chunk.closed)
            }
        }
    }

    // Keeps the resident roots no current view asks for before any detail page, as long as they
    // leave the views at least as many bytes of `remaining` as they take. Without its root, a mesh that comes back in view draws its classic
    // levels until the root has been read again, at many times the cost of its clusters.
    private mtd keepIdleRoots(remaining: *u64)
    {
        var allowed = deref remaining / 2
        let granted = allowed
        for key in .order
        {
            let entry = ref .entries[key & 0xFFFF_FFFF]
            if not entry.rootPages or not entry.resident
            {
                continue
            }

            let root = ref (unwrap .roots.tryFind(entry.load.mesh)).value
            if not root.tried and root.present == root.needed and root.bytes <= allowed
            {
                discard root.admit(ref allowed)
            }
        }

        deref remaining -= granted - allowed
    }

    mtd select(room: u64)
    {
        .order.resize(.entries.count)
        .roots.clear()
        .asked = 0
        var freshRoots = 0_u64
        for ref key, index in .order
        {
            let entry = ref .entries[index]
            deref key = (cast(u64, entry.rank) << 32) | index
            if entry.load.priority > 0 and entry.bytes != Swag.U64.Max
            {
                .asked += entry.bytes
            }

            if not entry.rootPages
            {
                continue
            }

            let root = ref .roots.findOrAdd(entry.load.mesh).value
            root.needed = entry.rootPages
            if entry.load.priority > 0 and not root.fresh
            {
                root.fresh = true
                freshRoots += 1
            }

            if entry.bytes != Swag.U64.Max
            {
                root.present += 1
                root.bytes = Cook.addWorkingBytes(root.bytes, 1, entry.bytes)
            }
        }

        Slice.sort(.order.toSlice())

        // Reserve complete roots of the current views first. A rejected root does
        // not block a smaller root of another mesh.
        var remaining = room
        for key in .order
        {
            if not freshRoots
            {
                break
            }

            let entry = ref .entries[key & 0xFFFF_FFFF]
            if entry.rootPages and entry.load.priority > 0
            {
                let root = ref (unwrap .roots.tryFind(entry.load.mesh)).value
                if not root.tried
                {
                    discard root.admit(ref remaining)
                    freshRoots -= 1
                }
            }
        }

        .keepIdleRoots(ref remaining)

        var detailFull = false
        .kept = 0
        .retired.clear()
        for key in .order
        {
            let entry = ref .entries[key & 0xFFFF_FFFF]
            var chosen = false
            if entry.rootPages
            {
                let root = ref (unwrap .roots.tryFind(entry.load.mesh)).value
                chosen = root.admit(ref remaining)

                // Retention visits live pages in bounded passes. A partially
                // observed retained root can keep its existing pages if they fit.
                if not chosen and root.present < root.needed and entry.resident and
                   entry.load.priority <= 0 and entry.bytes != Swag.U64.Max and entry.bytes <= remaining
                {
                    remaining -= entry.bytes
                    chosen = true
                }
            }
            else if not detailFull and entry.bytes != Swag.U64.Max
            {
                let root = entry.needsRoot ? .roots.tryFind(entry.load.mesh) : null
                // Retention scans only part of the live set. A resident detail
                // page can outlive a scan that missed its root. Keep it only
                // in spare space, never load new detail on that evidence.
                let partial = entry.resident and entry.load.priority <= 0 and
                              (not root or root.value.present < root.value.needed)
                if not entry.needsRoot or (root and root.value.admit(ref remaining)) or partial
                {
                    // The refinement stays a prefix so a rejected ancestor cannot
                    // be replaced by one of its descendants.
                    detailFull = entry.bytes > remaining
                    if not detailFull
                    {
                        remaining -= entry.bytes
                        chosen = true
                    }
                }
            }

            // Selected pages on a buffer that cannot stay are requested again, for another one.
            let move = chosen and .isLeaving(entry)
            if chosen and (not entry.resident or move)
            {
                .order[.kept] = key
                .kept += 1
            }

            if entry.needsDrop and (not chosen or move)
            {
                .retired.add(key)
            }
        }

        // Reads nobody waits for and the buffers the pool gives back go first. The other resident
        // pages leave as their room is needed, the least needed first: dropped at once, those of
        // the view just left would empty the pool long before the new ones arrive.
        .order.resize(.kept)
        for key in .retired where .isUrgentDrop(ref .entries[key & 0xFFFF_FFFF])
        {
            .order.add(key)
        }

        .urgent = .order.count
        for index in reversed(.retired.count)
        {
            let key = .retired[index]
            if not .isUrgentDrop(ref .entries[key & 0xFFFF_FFFF])
            {
                .order.add(key)
            }
        }

        .drop  = .kept
        .raise = 0
    }

    private mtd const isUrgentDrop(entry: *const ClusterPlanEntry)->bool
    {
        return not entry.resident or .isLeaving(entry)
    }

    private mtd const isLeaving(entry: *const ClusterPlanEntry)->bool
    {
        return entry.chunk < .closed.count and .closed[entry.chunk]
    }
}

impl Renderer
{
    // Uploads the pages that the loader has read since the last frame, the most needed first. A plan can hold tens of
    // thousands of pages: one that waited for the next pass over it would leave the coarsest shapes on screen until the last
    // request had left.
    mtd uploadReadClusters(streaming: *MeshStreaming, planner: *ClusterPlanner, spent: *u64, slice: u64, poolBudget: u64) fail
    {
        var clock: Time.Stopwatch
        if not streaming.untimed
        {
            clock.start()
        }

        let count = planner.reads.count
        var kept  = 0_u64
        var seen  = 0_u64
        while seen < count and (streaming.untimed or clock.elapsedMicroseconds() < slice)
        {
            let load = planner.reads[seen]
            seen += 1
            let mesh = ref streaming.meshes[load.mesh]
            if load.cluster >= mesh.clusters.clusters.count
            {
                continue
            }

            let cluster = ref mesh.clusters.clusters[load.cluster]
            if not cluster.request.isValid() or cluster.uploadSequence
            {
                continue
            }

            if eligibleCluster(mesh, cluster) and
               cluster.isWanted(streaming.plans) and
               .meshUploadFits(cluster.poolBytes())
            {
                .meshClusterUploads.clear()
                .pumpMeshCluster(streaming, mesh, load, spent)
                if not .meshClusterUploads.isEmpty()
                {
                    try .writeMeshCluster(streaming, load.mesh, load.cluster, poolBudget)
                    planner.chargeCaptured(cluster)
                }
            }

            if cluster.request.isValid() and not cluster.uploadSequence
            {
                planner.reads[kept] = load
                kept += 1
            }
        }

        // Close the gap that the uploaded pages leave before the ones not looked at.
        for index in reversed(kept)
        {
            planner.reads[seen - kept + index] = planner.reads[index]
        }

        for _ in seen - kept
        {
            discard planner.reads.popFront()
        }
    }

    mtd pumpClusterPlan(streaming: *MeshStreaming, planner: *ClusterPlanner, scheduler: *StreamingScheduler, room: u64, spent: *u64,
                        frame: StreamingFrameBudget = {}, poolBudget = Swag.U64.Max) fail
    {
        let time = ClusterStepTime.start(frame)

        // A trim publishes nothing: its plan retires the transfers.
        if not room
        {
            planner.uploads.clear()
        }

        // Publish what arrived without waiting for a pass over the plan to reach it again.
        var published: Time.Stopwatch
        if not streaming.untimed
        {
            published.start()
        }

        let publishSlice = time.next()
        while not planner.uploads.isEmpty()
        {
            let entry = planner.uploads.front()
            let dag   = ref streaming.meshes[entry.load.mesh].clusters
            if entry.load.cluster < dag.clusters.count and dag.clusters[entry.load.cluster].uploadSequence == entry.sequence
            {
                if published.elapsedMicroseconds() >= publishSlice or
                   not (expect cast(*VulkanDevice, .device)).streamDone(entry.sequence)
                {
                    break
                }

                try .writeMeshCluster(streaming, entry.load.mesh, entry.load.cluster, poolBudget)
            }

            discard planner.uploads.popFront()
        }

        if room
        {
            let uploading = .frameProfiler.beginJob("stream cluster uploads")
            defer .frameProfiler.endJob(uploading)
            try .uploadReadClusters(streaming, planner, spent, time.next(), poolBudget)
        }

        if planner.work.isPending()
        {
            return
        }

        // The worker can finish after a trim, a budget edit or another geometry admission.
        // Its cut still applies while the pool keeps most of the room it was made for: each
        // upload is admitted again below. A selection of whole buffers needs the same pool.
        // A hierarchy that arrives meanwhile (`clusterRevision`) leaves the captured ones as they are.
        let poolLimit = .clusterPoolLimit(poolBudget)
        if planner.running and not planner.measured
        {
            planner.measured = true
            let latency = cast(u32, .gpuCulling.cut.frames.count) + 1
            streaming.shadowScale.observe(planner.asked, Math.min(room, ClusterPagePool.payloadLimit(poolLimit)), planner.captureBatch, latency)
        }

        if planner.running and planner.captureActivity == streaming.clusterActivity and
           (room != 0 or planner.room == 0) and poolLimit >= planner.poolLimit - planner.poolLimit / 4 and
           (planner.closed.isEmpty() or planner.poolCommitted == .clusterPages.committedBytes)
        {
            // A stable dense cut should not stay busy recapturing the same settled pages.
            if planner.order.isEmpty() and
               streaming.matchedClusterCapture == planner.captureSerial and
               streaming.matchingClusterDemand == planner.entries.count and
               streaming.matchingClusterDemand == streaming.clusterDemand.count
            {
                streaming.clusterFeedbackPending = false
                return
            }

            defer
            {
                planner.used = .meshAdmissionBytes()
                planner.poolCommitted = .clusterPages.committedBytes
            }
            var clock: Time.Stopwatch
            if not streaming.untimed
            {
                clock.start()
            }

            // With nothing to load, the plan applies whole so that the pool settles.
            let limit = Math.min(room, ClusterPagePool.payloadLimit(poolLimit))
            let spare = Math.min(.meshUploadRoom(0), limit)
            let eager = planner.kept == 0 or limit == 0 ? planner.order.count : planner.urgent
            let applying = .frameProfiler.beginJob("stream cluster plan")
            defer .frameProfiler.endJob(applying)
            let dropSlice = time.next()
            while planner.drop != planner.order.count
            {
                if not streaming.untimed and clock.elapsedMicroseconds() >= dropSlice
                {
                    break
                }

                // Keep the room that the uploads of one frame can fill.
                if planner.drop >= eager and .clusterPages.hasRoom(spare, limit) and .meshUploadFits(spare)
                {
                    break
                }

                let load   = planner.entries[planner.order[planner.drop] & 0xFFFF_FFFF].load
                let spared = planner.drop >= planner.urgent and load.priority > 0 and planner.closed.isEmpty() and .clusterPages.payloadBytes <= Math.min(room, poolLimit)
                planner.drop += 1

                // The room that the plan lacked can have come back since: a page that a view asks for then stays. Not
                // while chunks leave the pool: the pages that move out of them need its place.
                if spared
                {
                    continue
                }

                .dropMeshCluster(streaming, load.mesh, load.cluster)
            }

            if planner.drop < eager
            {
                return
            }

            let slice = cast(u64, clock.elapsedMicroseconds()) + time.next()
            if planner.raise == 0
            {
                // The new plan orders the reads that the last one left.
                planner.reads.clear()
            }

            while planner.raise < planner.kept
            {
                if clock.elapsedMicroseconds() >= slice
                {
                    break
                }

                let load = planner.entries[planner.order[planner.raise] & 0xFFFF_FFFF].load
                planner.raise += 1
                let mesh    = ref streaming.meshes[load.mesh]
                let cluster = ref mesh.clusters.clusters[load.cluster]
                if mesh.stage == .Dormant
                {
                    continue
                }

                if cluster.uploadSequence
                {
                    try .writeMeshCluster(streaming, load.mesh, load.cluster, poolBudget)
                    continue
                }

                // Its upload follows its read ([[uploadReadClusters]]).
                if cluster.request.isValid()
                {
                    planner.reads.pushBack(load)
                    continue
                }

                if room and
                   .meshUploadFits(cluster.poolBytes()) and
                   mesh.pack and
                   not mesh.clustersFailed and
                   mesh.priority > 0 and
                   cluster.isWanted(streaming.plans)
                {
                    .meshClusterUploads.clear()
                    .pumpMeshCluster(streaming, mesh, load, spent)
                    if not .meshClusterUploads.isEmpty()
                    {
                        try .writeMeshCluster(streaming, load.mesh, load.cluster, poolBudget)
                    }

                    if cluster.request.isValid() and not cluster.uploadSequence
                    {
                        planner.reads.pushBack(load)
                    }
                }
            }

            // A view that asks for something else since the capture does not wait for the rest of the plan: its most needed pages
            // are asked for, and the next plan ranks the others with the new ones.
            if planner.raise != planner.kept and not streaming.clusterFeedbackPending
            {
                return
            }
        }

        planner.running = false
        if planner.captureCount and planner.captureActivity != streaming.clusterActivity
        {
            planner.clearCapture()
        }

        if not planner.captureCount or planner.captureDirty
        {
            if planner.frozenDemand.isEmpty()
            {
                streaming.clusterFeedbackPending = false
                planner.captureBatch = streaming.plans
                planner.captureCount = streaming.clusterDemand.count
                if not planner.captureCount
                {
                    return
                }
            }
            else
            {
                planner.captureCount = planner.frozenDemand.count
            }

            planner.captureActivity = streaming.clusterActivity
            planner.captureDirty    = false
            planner.capturedBytes   = 0
            planner.captureSerial   += 1
            planner.entries.clear()
        }

        let count = planner.captureCount
        if planner.entries.capacity < count
        {
            if count > ClusterPlanner.CapturePages
            {
                scheduler.submit(ref planner.work, func|planner, count|() { planner.entries.reserve(count) })
                return
            }

            planner.entries.reserve(count)
        }

        planner.capture(streaming, time.next())
        if planner.entries.count != count
        {
            return
        }

        planner.room   = room
        planner.budget = .meshMemoryBudget
        planner.used   = .meshAdmissionBytes()
        let alreadyUsed = planner.used - planner.capturedBytes
        let payload = ClusterPagePool.payloadLimit(poolLimit)
        let capacity = alreadyUsed < planner.budget ? Math.min(Math.min(room, payload), planner.budget - alreadyUsed) : 0
        planner.capturePool(ref .clusterPages, poolLimit)
        planner.clearCapture()

        // The pages that stay all go to the chunks that stay, when one does.
        let open = planner.closed.isEmpty() ? 0_u64 : .clusterPages.openBytes()
        let kept = open ? Math.min(capacity, open) : capacity
        planner.running  = true
        planner.measured = false
        scheduler.submit(ref planner.work, func|planner, scheduler, kept|()
        {
            let span = scheduler.beginWork("Plan mesh cluster residency")
            defer span.finish()
            planner.select(kept)
        })
    }
}
