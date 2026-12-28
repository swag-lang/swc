#global internal

using Core

struct ClusterPlanEntry
{
    load:     MeshClusterLoad
    bytes:    u64
    resident:  bool
    needsDrop: bool     // A resident page, pending read or submitted upload.
    rank:      u32
}

#[Swag.NoCopy]
struct ClusterPlanner
{
    work:     Swag.Work
    entries:  Array!{ClusterPlanEntry}
    order:    Array!{u64}
    revision: u64
    room:     u64
    budget:   u64
    used:     u64
    running:  bool
    kept:     u64
    drop:     u64
    raise:    u64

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
    const CapturePages      = 8192_u64
    const SmallCapturePages = 1024_u64

    mtd pending(revision: u64)->bool
    {
        return .captureCount != 0 or
               (.running and .revision == revision and
                (.work.isPending() or .drop != .order.count or .raise < .kept))
    }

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
        entry.bytes     = Swag.U64.Max
        entry.rank      = Swag.U32.Max
        entry.resident  = false
        entry.needsDrop = false
        cluster.captureSerial = 0
    }

    mtd capture(streaming: *MeshStreaming, frame: StreamingFrameBudget)
    {
        let demands = .frozenDemand.isEmpty() ? streaming.clusterDemand.toSlice() : .frozenDemand.toSlice()
        let stop = Math.min(.captureCount, .entries.count + CapturePages)
        let small = .captureCount <= SmallCapturePages
        var clock: Time.Stopwatch
        if not streaming.untimed
        {
            clock.start()
        }

        while .entries.count < stop and (small or (frame.hasRoom() and clock.elapsedMicroseconds() < 600))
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

                let live = cluster.holdsResources()
                if live
                {
                    cluster.captureSerial = .captureSerial
                    cluster.captureIndex  = cast(u32, index)
                }

                // Inactive or failed pages go after the last eligible page and are retired.
                let eligible = mesh.stage != .Dormant and mesh.pack and not mesh.clustersFailed and
                               (mesh.priority > 0 or cluster.resident)
                let key = eligible ? ~orderedBits(load.priority) : Swag.U32.Max
                .entries[index] = {load: load, bytes: eligible ? cluster.poolBytes() : Swag.U64.Max,
                                   resident: cluster.resident, needsDrop: live, rank: key}
            }
        }
    }

    mtd select(room: u64)
    {
        Slice.sort(.order.toSlice())
        var remaining = room
        var accepted  = 0_u64
        .kept = 0
        for key in .order
        {
            let entry = .entries[key & 0xFFFF_FFFF]
            let bytes = entry.bytes
            if bytes > remaining
            {
                break
            }

            remaining -= bytes
            accepted  += 1

            // Resident pages count against the budget. Only missing pages require service.
            if not entry.resident
            {
                .order[.kept] = key
                .kept         += 1
            }
        }

        // Retire only pages with resources to release. This runs on the planner worker so
        // a long suffix of cold pages cannot delay admissions across render frames.
        var end = .kept
        for key in .order.toSlice()[accepted to] where .entries[key & 0xFFFF_FFFF].needsDrop
        {
            .order[end] = key
            end        += 1
        }

        .order.resize(end)
        .drop  = .kept
        .raise = 0
    }
}

impl Renderer
{
    mtd pumpClusterPlan(streaming: *MeshStreaming, planner: *ClusterPlanner, scheduler: *StreamingScheduler, room: u64, spent: *u64,
                        frame: StreamingFrameBudget = {}) fail
    {
        if planner.work.isPending()
        {
            return
        }

        // The worker can finish after a trim, a budget edit or another geometry
        // admission. Apply its retirements and uploads only to the same budget.
        if planner.running and planner.revision == streaming.clusterRevision and
           planner.room == room and planner.budget == .meshMemoryBudget and planner.used == .meshAdmissionBytes()
        {
            // A stable dense cut should not stay busy recapturing the same settled pages.
            if planner.order.isEmpty() and planner.captureActivity == streaming.clusterActivity and
               streaming.matchedClusterCapture == planner.captureSerial and
               streaming.matchingClusterDemand == planner.entries.count and
               streaming.matchingClusterDemand == streaming.clusterDemand.count
            {
                streaming.clusterFeedbackPending = false
                return
            }

            defer planner.used = .meshAdmissionBytes()
            var clock: Time.Stopwatch
            if not streaming.untimed
            {
                clock.start()
            }

            for _ in 32
            {
                if planner.drop == planner.order.count or clock.elapsedMicroseconds() >= 750
                {
                    break
                }

                let load = planner.entries[planner.order[planner.drop] & 0xFFFF_FFFF].load
                planner.drop += 1
                let mesh = ref streaming.meshes[load.mesh]
                .dropMeshCluster(streaming, ref mesh.clusters, load.cluster)
            }

            if planner.drop != planner.order.count
            {
                return
            }

            while planner.raise < planner.kept
            {
                if clock.elapsedMicroseconds() >= 750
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
                    try .writeMeshCluster(streaming, mesh, load.cluster)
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
                        try .writeMeshCluster(streaming, mesh, load.cluster)
                    }
                }
            }

            if planner.raise != planner.kept
            {
                return
            }
        }

        planner.running = false
        if planner.captureCount and (planner.revision != streaming.clusterRevision or planner.captureActivity != streaming.clusterActivity)
        {
            planner.clearCapture()
        }

        if not planner.captureCount or planner.captureDirty
        {
            if planner.frozenDemand.isEmpty()
            {
                if streaming.clusterDemand.count > ClusterPlanner.SmallCapturePages and not frame.hasRoom()
                {
                    return
                }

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

            planner.revision        = streaming.clusterRevision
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

        planner.capture(streaming, frame)
        if planner.entries.count != count
        {
            return
        }

        planner.room   = room
        planner.budget = .meshMemoryBudget
        planner.used   = .meshAdmissionBytes()
        let alreadyUsed = planner.used - planner.capturedBytes
        let capacity = alreadyUsed < planner.budget ? Math.min(room, planner.budget - alreadyUsed) : 0
        planner.clearCapture()
        planner.running = true
        scheduler.submit(ref planner.work, func|planner, scheduler, capacity|()
        {
            let span = scheduler.beginWork("Plan mesh cluster residency")
            defer span.finish()
            planner.order.resize(planner.entries.count)
            for ref key, index in planner.order
            {
                deref key = (cast(u64, planner.entries[index].rank) << 32) | index
            }

            planner.select(capacity)
        })
    }
}
