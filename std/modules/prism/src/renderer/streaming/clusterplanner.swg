#global internal

using Core

struct ClusterPlanEntry
{
    load:     MeshClusterLoad
    bytes:    u64
    resident: bool
}

#[Swag.NoCopy]
struct ClusterPlanner
{
    work:     Swag.Work
    entries:  Array!{ClusterPlanEntry}
    order:    Array!{u64}
    revision: u64
    running:  bool
    kept:     u64
    drop:     u64
    raise:    u64
}

impl ClusterPlanner
{
    mtd select(room: u64)
    {
        Slice.sort(.order.toSlice())
        var remaining = room
        .kept = 0
        .drop = 0
        for key in .order
        {
            let entry = .entries[key & 0xFFFF_FFFF]
            let bytes = entry.bytes
            if bytes > remaining
            {
                break
            }

            remaining -= bytes
            .drop     += 1

            // The budget includes resident pages. The device only needs to service
            // missing ones. Compact the prefix without changing the eviction suffix.
            if not entry.resident
            {
                .order[.kept] = key
                .kept         += 1
            }
        }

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

        if planner.running and planner.revision == streaming.clusterRevision
        {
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

                let resident = .meshResidentBytes()
                let fits     = resident < .meshMemoryBudget and cluster.poolBytes() <= .meshMemoryBudget - resident
                if room and
                   fits and
                   mesh.pack and
                   not mesh.clustersFailed and
                   mesh.priority > 0 and
                   cluster.wanted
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
        if streaming.clusterDemand.isEmpty()
        {
            return
        }

        var resident = 0_u64
        planner.entries.clear()
        planner.order.clear()
        for load in streaming.clusterDemand
        {
            let mesh    = ref streaming.meshes[load.mesh]
            let cluster = ref mesh.clusters.clusters[load.cluster]
            if cluster.resident
            {
                resident += cluster.place.bytes
            }

            // Inactive or failed pages go after the last eligible page and are retired.
            let eligible = mesh.stage != .Dormant and
                           mesh.pack and
                           not mesh.clustersFailed and
                           (mesh.priority > 0 or cluster.resident)
            let key      = eligible ? ~orderedBits(cluster.priority) : Swag.U32.Max
            planner.order.add((cast(u64, key) << 32) | planner.entries.count)
            planner.entries.add({load, eligible ? cluster.poolBytes() : Swag.U64.Max, cluster.resident})
        }

        let classic  = .meshResidentBytes() - resident
        let capacity = classic < .meshMemoryBudget ? Math.min(room, .meshMemoryBudget - classic) : 0
        planner.revision = streaming.clusterRevision
        planner.running  = true
        scheduler.submit(ref planner.work, func|planner, scheduler, capacity|()
        {
            let span = scheduler.beginWork("Plan mesh cluster residency")
            defer span.finish()
            planner.select(capacity)
        })
    }
}
