#global public

using Core, Core.Math, Swag

internal impl MeshStreaming
{
    // A seeded GPU cut can cover the mesh before the classic merge arrives.
    // Ignore residency words from a hierarchy that has since been replaced.
    mtd const hasDrawableBase(index: u32, tables: *const ClusterCutTables)->bool
    {
        let mesh = ref .meshes[index]
        if mesh.whole or mesh.resident < mesh.levels.count
        {
            return true
        }

        return not mesh.cameraBaseMissing and
               not mesh.clustersFailed and
               not mesh.clusters.isEmpty() and
               tables.revision == .clusterRevision and
               index < tables.meshes.count and
               tables.meshes[index].groupCount == mesh.clusters.groups.count and
               tables.isResident(index, mesh.clusters.root())
    }

    // Lists a mesh once until the next reset, including base feedback that has no demand.
    #[Swag.Inline]
    mtd touchCameraDemand(index: u32)
    {
        if not .meshes[index].cameraTouched
        {
            .meshes[index].cameraTouched = true
            .cameraTouched.add(index)
        }
    }

    // Records how a camera's draw path handled a primitive without classic buffers.
    mtd noteCameraBase(primitive: u32, drawable: bool)
    {
        if primitive < .byPrimitive.count and .byPrimitive[primitive] != NotStreamed
        {
            let index = .byPrimitive[primitive]
            .touchCameraDemand(index)
            let mesh = ref .meshes[index]
            mesh.cameraPageDrawn = mesh.cameraPageDrawn or drawable
            mesh.cameraBaseMissing = mesh.cameraBaseMissing or not drawable
        }
    }

    mtd resetCameraDemand(primitives: [..] const GpuPrimitive = [])
    {
        .visible = 0
        .missing = 0
        .missingWaiting = 0
        .missingFailed  = 0
        .coarse  = 0
        for index in .cameraTouched
        {
            let streamed = ref .meshes[index]
            streamed.cameraTouched = false
            if index >= .active.positions.count or not .active.positions[index]
            {
                continue
            }

            if streamed.seen
            {
                .visible += 1

                // A new header can describe different levels while the previous buffers still draw.
                let indexed = streamed.primitive < primitives.count and primitives[streamed.primitive].indexCount != 0
                let classic = streamed.whole or streamed.resident < streamed.levels.count
                let paged   = streamed.cameraPageDrawn and not streamed.cameraBaseMissing
                if not indexed and not classic and not paged
                {
                    .missing += 1
                    .missingWaiting += streamed.waitingCook ? 1 : 0
                    .missingFailed  += streamed.stage == .Failed ? 1 : 0
                }
                else if streamed.resident and
                        streamed.resident < streamed.levels.count and
                        streamed.levels[streamed.resident].error * streamed.scale > .levelError
                {
                    .coarse += 1
                }
            }

            streamed.scale    = 0
            streamed.coverage = 0
            streamed.seen     = false
            streamed.cameraPageDrawn = false
            streamed.cameraBaseMissing = false
        }

        .cameraTouched.clear()
    }

    mtd addInstanceDemand(primitive: u64, sample: CullDemand, weight: f32, paged: bool)
    {
        let index = .byPrimitive[primitive]
        if index != NotStreamed
        {
            if not .meshes[index].seen
            {
                .touchCameraDemand(index)
            }
            let mesh = ref .meshes[index]
            mesh.coverage = Math.min(mesh.coverage + sample.coverage * weight, 1)
            // Keep visibility and priority, but let the cut report the pages
            // and any actual classic fallback. Images still use the full sample.
            if not paged
            {
                mesh.scale = Math.max(mesh.scale, sample.scale)
            }

            mesh.seen     = true
        }
    }

    mtd restoreCameraDemand(planner: *const MeshPlanner)
    {
        for index in .cameraTouched where index < .active.positions.count and .active.positions[index]
        {
            let mesh = ref .meshes[index]
            mesh.seen     = false
            mesh.scale    = 0
            mesh.coverage = 0
        }

        for sample in planner.cameraDemand where .active.positions[sample.mesh]
        {
            .touchCameraDemand(sample.mesh)
            let mesh = ref .meshes[sample.mesh]
            mesh.seen     = true
            mesh.scale    = sample.scale
            mesh.coverage = sample.coverage
        }
    }

    mtd const hasPreviousClusterDemand()->bool
    {
        return .liveWanted < .liveClusters.count and (.retiringCount != 0 or .retirementPlan != .plans)
    }

    mtd trackCluster(load: MeshClusterLoad, cluster: *MeshCluster)
        where ends .liveClusters
    {
        Swag.assert(cluster.liveIndex == 0)
        .liveClusters.add(load)
        cluster.liveIndex = cast(u32, .liveClusters.count)
        .liveWanted += cast(u64, cluster.isWanted(.plans))
    }

    mtd untrackCluster(cluster: *MeshCluster)
    {
        if not cluster.liveIndex
        {
            return
        }

        var position = cast(u64, cluster.liveIndex - 1)
        if position < .retiringCount
        {
            // Keep every unvisited page in the prefix even when another plan drops a page.
            .retiringCount -= 1
            .moveLiveCluster(.retiringCount, position)
            position = .retiringCount
        }

        .moveLiveCluster(.liveClusters.count - 1, position)
        .liveClusters.resize(.liveClusters.count - 1)
        .liveWanted -= cast(u64, cluster.isWanted(.plans))
        cluster.liveIndex = 0
    }

    private mtd moveLiveCluster(source, destination: u64)
    {
        if source == destination
        {
            return
        }

        let load = .liveClusters[source]
        .liveClusters[destination] = load
        .meshes[load.mesh].clusters.clusters[load.cluster].liveIndex = cast(u32, destination + 1)
    }

    mtd resetClusterDemand()
        where ends .clusterDemand
    {
        // Old demand is invalidated as a batch. Only pages with resources need a
        // subsequent retirement pass. Cold pages require no individual reset.
        .matchingClusterDemand = 0
        .matchedClusterCapture = 0
        if let planner = .planner
        {
            let capture = ref planner.clusters
            capture.freezeDemand(ref .clusterDemand, .plans)
            if capture.running and not capture.work.isPending() and capture.order.isEmpty()
            {
                .matchedClusterCapture = capture.captureSerial
            }
        }

        .clusterDemand.clear()
        .liveWanted = 0
        .plans += 1
        .retryClusters()

        // Shadow views stream beside the clusters the camera measures.
        .addClusterDemand(.shadowClusters.toSlice())
        .shadowClusters.clear()
    }

    // Returns a time or count limit of one frame, `amount` at the target frame rate.
    mtd const slice(amount: u64)->u64 => cast(u64, cast(f64, amount) * .pace)

    // Adds `demands` to the clusters the plan to come needs.
    mtd addClusterDemand(demands: [..] const MeshClusterDemand)
        where ends .clusterDemand
    {
        for demand in demands where .meshes[demand.mesh].stage != .Dormant
        {
            .wantCluster(demand.mesh, demand.cluster, demand.priority)
        }
    }

    mtd wantCluster(mesh, number: u32, priority: f32)
        where ends .clusterDemand
    {
        let cluster = ref .meshes[mesh].clusters.clusters[number]
        if not cluster.isWanted(.plans)
        {
            .keepCluster({mesh, number}, cluster, Math.max(priority, 0))
        }
        else if priority > cluster.priority
        {
            let entry = ref .clusterDemand[cluster.demandIndex]
            .matchingClusterDemand -= cast(u64, entry.matchesPlan)
            cluster.priority = priority
            entry.priority = priority
            entry.matchesPlan = .matchesClusterDemand(cluster.demandIndex, entry)
            .matchingClusterDemand += cast(u64, entry.matchesPlan)
            if let planner = .planner
            {
                let capture = ref planner.clusters
                if capture.captureCount and capture.captureBatch == .plans and
                   capture.frozenDemand.isEmpty() and cluster.demandIndex < capture.captureCount
                {
                    capture.captureDirty = true
                }
            }
        }

        cluster.needed = .plans
    }

    mtd keepCluster(load: MeshClusterLoad, cluster: *MeshCluster, priority = 0_f32)
        where ends .clusterDemand
    {
        var demand = load
        demand.priority = priority
        cluster.demandIndex = cast(u32, .clusterDemand.count)
        demand.matchesPlan = .matchesClusterDemand(cluster.demandIndex, ref demand)
        .clusterDemand.add(demand)
        .matchingClusterDemand += cast(u64, demand.matchesPlan)
        .liveWanted += cast(u64, cluster.liveIndex != 0)
        cluster.wantedBatch = cast(u64, .plans) + 1
        cluster.priority    = priority
    }

    private mtd const matchesClusterDemand(position: u32, demand: *const MeshClusterLoad)->bool
    {
        if not .matchedClusterCapture
        {
            return false
        }

        let planner = ref (unwrap .planner).clusters
        if not planner.running or planner.captureSerial != .matchedClusterCapture or position >= planner.entries.count
        {
            return false
        }

        let known = ref planner.entries[position]
        let same = known.load.mesh == demand.mesh and known.load.cluster == demand.cluster and known.load.priority == demand.priority
        if not same
        {
            return false
        }

        let mesh = ref .meshes[demand.mesh]
        let cluster = ref mesh.clusters.clusters[demand.cluster]
        return eligibleCluster(mesh, cluster) == (known.bytes != Swag.U64.Max)
    }

    // Reports whether a view needs a cluster the plans have not read yet: only its demand, renewed
    // by every draw, holds its place.
    mtd const awaitsClusterReads()->bool
    {
        for load in .clusterDemand
        {
            let cluster = ref .meshes[load.mesh].clusters.clusters[load.cluster]
            if cluster.priority > 0 and
               not cluster.resident and
               not cluster.request.isValid() and
               cluster.uploadSequence == 0
            {
                return true
            }
        }

        return false
    }

    // Keep the last draws until after planning, so a fading level can survive a view change.
    // Renew recent classic caster demand between draws of retained atlas views or cached pages.
    mtd resetDrawDemand(holdCasters, holdPagedCasters: bool)
    {
        for index in .active.items
        {
            let streamed = ref .meshes[index]
            let atlas    = holdCasters ? streamed.casters.held(.plans) : 0
            let paged    = holdPagedCasters ? streamed.pagedCasters.held(.plans) : 0
            streamed.shadow = Math.max(atlas, paged)
            streamed.drawn  = NoLevel
        }
    }

    // Returns how much the screen needs a primitive: the log2 of the share of the screen its
    // draws covered, and of its caller's priority.
    mtd const need(streamed: *const StreamedMesh)->f32 => meshNeed!{StreamedMesh}(streamed)

    // Urgency of the first data of a primitive.
    mtd const coarsePriority(streamed: *const StreamedMesh)->f32
    {
        let boost = streamed.handoffRefs ? StreamingUpload.HandoffReadBoost : 0
        let need = .need(streamed)
        if streamed.eagerIndices and streamed.resident >= streamed.levels.count and streamed.eagerPlacements > 1 and streamed.priority > 0
        {
            // Coverage saturates at one screen. A single base can still
            // supply many more placements than a less frequent mesh.
            return CoarsePriority + need + boost + Math.log2(cast(f32, streamed.eagerPlacements))
        }

        return CoarsePriority + need + boost
    }

    mtd const levelPriority(streamed: *const StreamedMesh, level: u32)->f32
    {
        if level + 1 == streamed.levels.count
        {
            return .coarsePriority(streamed)
        }

        return meshLevelPriority!{StreamedMesh}(streamed, level, .levelError, .shadowError)
    }

    mtd const wantedLevel(streamed: *const StreamedMesh)->u32 => wantedMeshLevel!{StreamedMesh}(streamed, .levelError, .shadowError)

    mtd plan(budget: u64)
        where ends .planScratch.keys
        where ends .planScratch.steps
    {
        .clusterBudget = .planScratch.planMeshes!{StreamedMesh}(.meshes.toSlice(), .active.items.toSlice(), budget, .wholeBytes, .levelError, .shadowError)
        .neededBytes   = .planScratch.needed
    }

    // Requests the levels the plan gives a primitive and it does not hold, coarsest first, at the
    // priorities of its current need; releases the loads of those finer, delivered or not. A
    // primitive that kept only some of the levels it cooked reads its pack again for the others.
    mtd updateLevels(index: u32, baseOnly = false)
    {
        if .followPublication(index)
        {
            return
        }

        let streamed = ref .meshes[index]
        if streamed.stage == .Resident and streamed.limitedCook
        {
            return
        }

        if streamed.stage == .Resident and streamed.levels.count
        {
            if streamed.target >= streamed.resident
            {
                streamed.sourceGoal = NoLevel
            }
            else if streamed.priority <= 0
            {
                // Paused: its finer levels wait for a positive priority.
                return
            }
            else if streamed.packless
            {
                // Retry only on a new demand. In particular a refused GPU
                // allocation must not start another source cook each frame.
                if streamed.sourceGoal != streamed.target
                {
                    streamed.sourceGoal = streamed.target
                    .loadWhole(index, true)
                }
            }
            else if not streamed.pack
            {
                streamed.reopen = true
                .begin(index)
            }

            return
        }

        if streamed.stage != .Levels or streamed.levels.isEmpty()
        {
            return
        }

        let resident = Math.min(streamed.resident, cast(u32, streamed.levels.count))

        // A ready read is not a drawable level. Advance only after publication,
        // even when a traced proxy needs the entire chain.
        let advance = resident and (baseOnly or streamed.target < resident)
        let first = advance ? resident - 1 : resident
        let retryLevel = streamed.uploadRetry ? .retryUploads[streamed.uploadRetry - 1].level : NoLevel
        if streamed.uploadRetry and (retryLevel < first or retryLevel >= resident)
        {
            .clearUploadRetry(index)
        }

        for level in first
        {
            let slot = ref streamed.levels[level]
            .forget(slot.request)
            slot.request   = {}
            slot.ready     = false
            slot.cutTicket = 0
        }

        for offset in reversed(resident - first)
        {
            let level = first + cast(u32, offset)
            if streamed.uploadRetry and level == retryLevel
            {
                break
            }

            let slot  = ref streamed.levels[level]
            if slot.ready
            {
                continue
            }

            let priority = .levelPriority(streamed, level)
            if not slot.request.isValid()
            {
                if let planner = .planner where streamed.cuts and not baseOnly and
                                                level + 1 < streamed.levels.count and
                                                streamed.clusters.clusters.count > MeshCutRequests.InlinePages
                {
                    if not slot.cutTicket
                    {
                        slot.cutTicket = planner.cuts.enqueue(index, level)
                        if not slot.cutTicket
                        {
                            planner.requestsToVisit = .active.items.count
                        }
                    }

                    // Build coarser cuts first while leaving the other meshes their turn.
                    break
                }

                slot.priority = priority
                if streamed.cuts
                {
                    slot.request = .requestCut(streamed, slot.threshold, priority)
                }
                else
                {
                    slot.request = .loader.request({source: unwrap streamed.pack,
                                                    resource: MeshCook.Resource,
                                                    offset: slot.part.offset,
                                                    size: slot.part.size,
                                                    priority: priority, meshBounds: .prepareBounds ? .Geometry : .None,
                                                    profileAsset: streamed.profileName, profileType: .Mesh})
                }

                .owners.add(slot.request.id(), index)
            }
            else if Math.abs(priority - slot.priority) > PriorityStep
            {
                slot.priority = priority
                .loader.setPriority(slot.request, priority)
            }
        }
    }

    // Requests a cut inline on synchronous devices and for small cuts.
    mtd requestCut(streamed: *const StreamedMesh, threshold, priority: f32)->Streaming.Request
        where ends .loader
    {
        let dag = ref streamed.clusters
        return requestMeshCut(ref .loader, unwrap streamed.pack, dag.groups.toSlice(), dag.clusters.toSlice(),
                              threshold, priority, streamed.profileName, .prepareBounds)
    }

    // Follows the demand the last frame measured: requests the levels each primitive needs, and
    // gives the first loads of the others the priority of their coverage.
    mtd followDemand()
    {
        for index in .active.items
        {
            .followDemandOf(index)
        }
    }

    mtd followDemandOf(index: u32)
    {
        let streamed = ref .meshes[index]
        switch streamed.stage
        {
        case .Levels, .Resident:
            .updateLevels(index)

        case .Header, .Whole:
            if streamed.waitingCook
            {
                .loadWhole(index, streamed.wholeCooking, retry: streamed.retriedRead)
                return
            }

            let priority = .coarsePriority(streamed)
            let request  = streamed.stage == .Header ? streamed.head : streamed.request
            if request.isValid() and Math.abs(priority - streamed.requested) > PriorityStep
            {
                streamed.requested = priority
                .loader.setPriority(request, priority)
            }

        default:
            break
        }
    }

    // A read can recover without another activation. Failures after the decode starts are final.
    mtd failedWhole(index: u32, request: Streaming.Request)
    {
        let streamed = ref .meshes[index]
        let failure  = .loader.requestFailure(request)
        let retry    = not streamed.retriedRead and (failure.kind == .DependencyRead or failure.kind == .OtherSource)
        reportViewMeshLoadFailure(.activity, streamed.profileName.toString(), retry ? "" : failure.message, generation: .cookGeneration)
        .stop(index)
        if retry
        {
            .loadWhole(index, streamed.wholeCooking, retry: true)
            return
        }

        streamed.stage = .Failed
    }

    // Changes the priority of one streamed primitive, applying it to its pending requests.
    mtd setPriority(index: u32, priority: f32)
    {
        let streamed = ref .meshes[index]
        streamed.priority = priority
        switch streamed.stage
        {
        case .Header, .Whole, .Levels:
            if priority <= 0
            {
                .stop(index)
                streamed.stage = .Paused
            }

        case .Paused:
            if priority > 0
            {
                .begin(index)
            }

        default:
            break
        }

        .followDemandOf(index)
    }

    mtd stats()->MeshStreamingStats
    {
        var result: #returntype
        result.primitives   = cast(u32, .meshes.count)
        result.active       = cast(u32, .active.items.count)
        result.pendingPacks = .pendingPacks
        for index in .active.items
        {
            let streamed = ref .meshes[index]
            result.regions += cast(u32, streamed.clusters.clusters.count)
            if streamed.whole or streamed.resident < streamed.levels.count
            {
                result.resident += 1
            }

            if streamed.stage == .Failed
            {
                result.failed += 1
            }

            if streamed.levels.count
            {
                result.cooked         += 1
                result.levels         += cast(u32, streamed.levels.count)
                result.residentLevels += cast(u32, streamed.levels.count) - streamed.resident
                let coarsest = cast(u32, streamed.levels.count - 1)
                for level in Math.min(streamed.proxy, coarsest) until coarsest
                {
                    result.proxyBytes += streamed.levels[level].bytes
                }
            }
        }

        for load in .clusterDemand
        {
            let cluster = ref .meshes[load.mesh].clusters.clusters[load.cluster]
            if not cluster.resident and (cluster.priority > 0 or cluster.request.isValid() or cluster.uploadSequence != 0)
            {
                result.pendingRegions += 1
            }
        }

        result.residentRegions = .residentRegions
        result.loadedRegions   = .loadedRegions
        result.releasedRegions = .releasedRegions
        result.bytes           = .bytes
        result.mappedPageUploadBytes = .mappedPageUploadBytes
        result.evicted         = .evicted
        result.released        = .released
        result.loader          = .loader.stats()
        return result
    }
}
