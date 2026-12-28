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
}

impl ClusterPlanner
{
    mtd pending(revision: u64)->bool
    {
        return .running and .revision == revision and
               (.work.isPending() or .drop != .order.count or .raise < .kept)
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
    mtd pumpClusterPlan(streaming: *MeshStreaming, planner: *ClusterPlanner, scheduler: *StreamingScheduler, room: u64, spent: *u64) fail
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
        streaming.clusterFeedbackPending = false
        if streaming.clusterDemand.isEmpty()
        {
            return
        }

        var candidateBytes = 0_u64
        planner.entries.resize(streaming.clusterDemand.count)
        for load, index in streaming.clusterDemand
        {
            let mesh    = ref streaming.meshes[load.mesh]
            let cluster = ref mesh.clusters.clusters[load.cluster]
            if cluster.resident or cluster.uploadSequence
            {
                candidateBytes += cluster.place.bytes
            }

            // Inactive or failed pages go after the last eligible page and are retired.
            let eligible = mesh.stage != .Dormant and
                           mesh.pack and
                           not mesh.clustersFailed and
                           (mesh.priority > 0 or cluster.resident)
            let key      = eligible ? ~orderedBits(cluster.priority) : Swag.U32.Max
            planner.entries[index] = {load: load, bytes: eligible ? cluster.poolBytes() : Swag.U64.Max,
                                      resident: cluster.resident, needsDrop: cluster.holdsResources(), rank: key}
        }

        planner.room     = room
        planner.budget   = .meshMemoryBudget
        planner.used     = .meshAdmissionBytes()
        let alreadyUsed = planner.used - candidateBytes
        let capacity = alreadyUsed < planner.budget ? Math.min(room, planner.budget - alreadyUsed) : 0
        planner.revision = streaming.clusterRevision
        planner.running  = true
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
