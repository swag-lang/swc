#global public

using Core, Core.Math, Swag

internal impl MeshStreaming
{
    // Reports whether a load of a primitive may look for its pack in the cache.
    mtd const canCook(streamed: *const StreamedMesh)->bool
    {
        let terrain = streamed.file?.terrain orelse false
        return .cache != null and not terrain and (not streamed.backing or streamed.cook.paged)
    }

    // Requests what a primitive reads first. `stamps` are those of a burst of such calls.
    mtd begin(index: u32, stamps: maybe *Cook.SourceStampRequests = null)
    {
        let streamed = ref .meshes[index]
        if streamed.limitedCook
        {
            streamed.limitedCook = false
            streamed.packless    = false
        }

        if streamed.pack and not streamed.reopen and not streamed.packless
        {
            if not streamed.localCook or File.exists(streamed.cookPath)
            {
                streamed.stage = .Levels
                .updateLevels(index)
                return
            }

            // A dormant mesh can still hold the index of a file evicted by another scene.
            .retireLevelPack(streamed)
        }

        if not streamed.cook.enabled
        {
            .loadWhole(index, false)
            return
        }

        if streamed.eagerIndices
        {
            .lookupEagerMesh(index)
            return
        }

        // Hashes the ranges unless the source index knows them, then finds the key in the tiers.
        streamed.stage     = .Header
        streamed.looking   = true
        streamed.requested = .coarsePriority(streamed)
        .forget(streamed.head)
        .releaseLookupRead(streamed)
        let source: Streaming.ISource = streamed.backing orelse .source
        let resource = streamed.backing ? WorldPack.Resource : ""
        let recipe   = MeshCook.recipe(unwrap streamed.file, streamed.cook.paged, streamed.cook.rawPages)
        var retain = false
        if let backing = streamed.backing where .onDemand and not streamed.reopen
        {
            if backing is Streaming.Pack.Source as pack
            {
                retain = .admitLookupRead(streamed, pack)
            }
        }

        streamed.head = (unwrap .cache).requestLookup(ref .loader, source, recipe, streamed.requested, streamed.profileName, .Mesh,
                                                      includeDigests: true, stamps: stamps, packedResource: resource, fileRanges: not streamed.backing,
                                                      allowEncodedShared: true, packedRead: retain ? ref streamed.lookupRead : null)
        .owners.add(streamed.head.id(), index)
    }

    // Limit the destinations that a lookup can hold across delivery to the renderer.
    // The loader still charges the reads and the pack's temporary buffers normally.
    mtd admitLookupRead(mesh: *StreamedMesh, pack: *const Streaming.Pack.Source)->bool
    {
        let file = unwrap mesh.file
        if file.ranges.count != 1
        {
            return false
        }

        let range = ref file.ranges[0]
        let room  = .loader.lookupStagingRoom(.lookupBytes)
        if not range.size or range.size > room or range.isEncoded()
        {
            return false
        }

        let read = Streaming.Read{resource: String.from(WorldPack.Resource), offset: range.offset, size: range.size, outputSize: range.size}
        let size = Streaming.StagingArena.capacityFor(range.size)
        let cost = Cook.addWorkingBytes(size, pack.readStaging(ref read).reading, 1)
        if cost > room
        {
            return false
        }

        mesh.lookupBytes = cost
        .lookupBytes += cost
        return true
    }

    mtd releaseLookupRead(mesh: *StreamedMesh)
    {
        if mesh.lookupRead.isValid()
        {
            .loader.release(mesh.lookupRead)
            mesh.lookupRead = {}
        }

        .lookupBytes -= mesh.lookupBytes
        mesh.lookupBytes = 0
    }

    // Takes the lookup of the pack of a primitive: reads the index of the pack found, or cooks
    // the primitive, or reads it whole without cooking when nothing is cooked on demand.
    mtd readLookup(index: u32)
    {
        let streamed = ref .meshes[index]
        streamed.looking = false
        var result: Cook.StreamedLookup
        let data = .loader.data(streamed.head)
        if streamed.eagerIndices
        {
            result.lookup = catch Cook.Lookup.decode(data) orelse Cook.Lookup{}
        }
        else
        {
            result = catch Cook.StreamedLookup.decode(data) orelse Cook.StreamedLookup{}
        }

        let lookup = ref result.lookup
        if not lookup.key.isEmpty()
        {
            streamed.cook.key = lookup.key
        }

        streamed.cookDigests = #move result.digests
        if lookup.isHit()
        {
            .releaseLookupRead(streamed)
            // A cook may have published the pack over a file the source still holds open.
            streamed.cookPath  = lookup.path
            streamed.localCook = (unwrap .cache).lookupUsesLocalFile(lookup)
            .source.reopen(streamed.cookPath)
            .requestHead(index, Streaming.Pack.Alignment)
            return
        }

        if streamed.reopen
        {
            .keepCookedLevels(index)
            return
        }

        // A primitive read without cooking is delivered whole, without levels.
        let cooking = .onDemand and not lookup.key.isEmpty()
        streamed.cook.enabled = cooking
        let retained = streamed.lookupRead
        streamed.lookupRead = {}
        defer if retained.isValid()
        {
            .loader.release(retained)
        }

        .stop(index)
        .loadWhole(index, cooking, retained: retained)
    }

    // Keep the drawable levels when the new pack cannot be reopened. A later
    // plan can still request detail from the source without polling the cache.
    mtd keepCookedLevels(index: u32)
    {
        let streamed = ref .meshes[index]
        .stop(index)
        streamed.reopen   = false
        streamed.packless = true
        streamed.stage    = .Resident
        if not .onDemand or not streamed.file
        {
            // Recovery needs both permission to cook and a source that can be read again.
            streamed.awaitingClusters = false
            streamed.limitedCook      = true
        }

        if streamed.awaitingClusters
        {
            streamed.awaitingClusters = false
            .loadWhole(index, true)
        }
    }

    // Requests the first `size` bytes of the pack of a primitive; the index of a mesh pack fits
    // in the first chunk boundary.
    mtd requestHead(index: u32, size: u64)
    {
        let streamed = ref .meshes[index]
        .forget(streamed.head)
        streamed.requested = .coarsePriority(streamed)
        let cache = .cache
        let source: Streaming.ISource = .source
        let files = cache ? cache.packFiles(streamed.cookPath, source) : source
        streamed.head      = .loader.request({source: files,
                                              resource: streamed.cookPath.toString(),
                                              size: size,
                                              priority: streamed.requested,
                                              profileAsset: streamed.profileName, profileType: .Mesh})
        .owners.add(streamed.head.id(), index)
    }

    // Requests the ranges of a primitive, then the decode of its streams from them; the decode
    // cooks its levels when `cooking`.
    mtd loadWhole(index: u32, cooking: bool, retry = false, retained: Streaming.Request = {})
    {
        let streamed = ref .meshes[index]
        streamed.requested    = .coarsePriority(streamed)
        streamed.wholeCooking = cooking
        streamed.retriedRead  = retry
        if streamed.eagerIndices
        {
            .loadEagerMesh(index, cooking)
            return
        }

        let file    = unwrap streamed.file
        let files: Streaming.ISource = .source
        let backing = streamed.backing
        let source  = backing orelse files
        var cook    = streamed.cook
        if streamed.packless
        {
            // A failed reopen needs an independent delivery with every in-memory cut.
            cook.enabled = false
        }

        let cache = .cache
        let busy  = Cook.holdsProcessCookMemory()
        let limit = cache ? cache.cookMemoryLimit() : Cook.cookHeadroom(.decodeBudget)
        var bytes = cooking ? MeshCook.workingBytes(file, cook.paged) : MeshCook.decodeBytes(file)

        // A simultaneous cook can temporarily lower headroom. Retry through the existing
        // demand queue when its charge is released, rather than settle for less detail.
        let configured = cache ? cache.options.cookMemoryBudget : .decodeBudget
        if bytes > limit and bytes <= configured and busy
        {
            streamed.stage = .Whole
            .waitForCook(streamed, true)
            return
        }

        var limited = false
        if cooking and bytes > limit and cook.paged
        {
            // The fallback is temporary. Its output never enters the full hierarchy key.
            cook.paged   = false
            cook.enabled = false
            limited      = true
            bytes        = MeshCook.workingBytes(file, false)
        }

        if bytes > limit
        {
            if not backing and .loadPreview(index, file, limit, cooking)
            {
                return
            }

            .waitForCook(streamed, false)
            streamed.stage = .Failed
            cache?.noteLimitedMeshCook()
            reportViewCook(.activity, .Meshes, .Unavailable, generation: .cookGeneration)
            let error = Format.toString("Need %, budget %", Format.byteSize(bytes), Format.byteSize(limit))
            reportViewMeshLoadFailure(.activity, streamed.profileName.toString(), error.toString(), generation: .cookGeneration)
            return
        }

        let verify = cooking and
                     not limited and
                     not streamed.packless and
                     not cook.key.isEmpty() and
                     streamed.cookDigests.count == file.ranges.count

        // Join by recipe before scheduling the ranges. Physical reads still use their own locations.
        let share = verify and not retry and not backing
        .forget(streamed.request)
        streamed.request = {}
        streamed.stage   = .Whole
        if share
        {
            let joined = .loader.joinContent(cook.key.digest, streamed.requested)
            if joined.isValid()
            {
                .waitForCook(streamed, false)
                streamed.request = joined
                .owners.add(joined.id(), index)
                return
            }
        }

        let reuse = verify and file.ranges.count == 1 and retained.isValid()
        if not reuse and file.ranges.count and not .loader.canStageSource(file.ranges[0].size)
        {
            .waitForCook(streamed, true)
            return
        }

        let cookMemory = .reserveDecode(bytes)
        .waitForCook(streamed, not cookMemory.hasValue())
        if streamed.waitingCook
        {
            return
        }

        streamed.limitedCook = limited
        if limited
        {
            cache?.noteLimitedMeshCook()
        }

        var ranges: Array!{Streaming.Request}
        ranges.reserve(file.ranges.count)
        for ref range, number in file.ranges
        {
            if reuse
            {
                ranges.add(retained)
                continue
            }

            var key = range.key()
            if verify
            {
                key = Hash.xxHash64(streamed.cookDigests[number], key ^ 0x1B3C_E645_C2AD_AFE3)
                key = key ? key : 1
            }

            var decode: maybe func||(*Streaming.DecodeContext) fail
            if range.isEncoded()
            {
                decode = func|range, verify|(context: *Streaming.DecodeContext) fail
                {
                    context.output = try range.decode(context.input)
                    if verify
                    {
                        context.output.add(Hash.Md5.compute(context.input))
                    }
                }
            }

            let desc = Streaming.RequestDesc{source: source,
                                             resource: backing ? WorldPack.Resource : range.path.toString(),
                                             offset: range.offset,
                                             size: range.size,
                                             priority: streamed.requested,
                                             key: key,
                                             decode: decode, decodeFile: streamed.terrainFile,
                                             profileAsset: streamed.profileName, profileType: .Mesh, cookMemory: cookMemory, cookInput: true,
                                             transientFile: verify and not backing}
            if retry and not backing
            {
                .source.reopen(range.path.toString())
            }

            ranges.add(retry ? .loader.retryRead(desc) : .loader.request(desc))
        }

        var desc = Streaming.RequestDesc{priority: streamed.requested, after: ranges.toSlice(), profileAsset: streamed.profileName,
                                         profileType: .Mesh, cookMemory: cookMemory, decodeFile: streamed.terrainFile}
        if .prepareBounds
        {
            desc.meshBounds = cooking ? .Cooked : .Geometry
        }

        if cooking
        {
            // The cache belongs to the renderer, which waits for every decode.
            let cache    = unwrap .cache
            let activity = .activity
            let generation = .cookGeneration
            trackViewCook(ref desc, activity, .Meshes, retry, generation)
            desc.decode = func|file, cook, cache, activity, generation, verify, limited|(context: *Streaming.DecodeContext) fail
            {
                reportViewActivity(activity, .Meshes, generation: generation)
                reportViewCook(activity, .Meshes, .Started, generation: generation)
                defer #fail reportViewCook(activity, .Meshes, context.isCancelled() ? .Cancelled : .Failed, generation: generation)
                let cooked = try decodeCookedMesh(context, file, cook, cache, verify)
                if context.isCancelled()
                {
                    reportViewCook(activity, .Meshes, .Cancelled, generation: generation)
                    return
                }

                reportViewCook(activity, .Meshes, cooked and not limited ? .Finished : .Failed, generation: generation)
                if limited
                {
                    reportViewMeshLoadFailure(activity, "Meshes", "Low RAM: classic LODs until reload", generation: generation)
                }
            }
        }
        else
        {
            desc.decode = func|file|(context: *Streaming.DecodeContext) fail
            {
                try decodeGeometry(context, file)
            }
        }

        streamed.request = share ? .loader.requestContent(desc, cook.key.digest) : .loader.request(desc)
        .owners.add(streamed.request.id(), index)

        // The decode holds its ranges until it has read them. The lookup's caller
        // releases the retained tickets even if the cook could not be admitted.
        for request in ranges where request != retained
        {
            .loader.release(request)
        }
    }

    mtd reserveDecode(bytes: u64)->Shared!{Cook.MemoryCharge}
    {
        if let cache = .cache
        {
            return cache.reserveCookMemory(bytes, .Meshes)
        }

        return Cook.reserveProcessCookMemory(bytes, .decodeBudget, .Meshes)
    }

    // Schedules temporary geometry without filling the whole-source loader
    // or publishing a degraded result under the key of the full mesh.
    mtd loadPreview(index: u32, file: *const PrimitiveFile, limit: u64, cooking: bool)->bool
    {
        let grid = meshPreviewGrid(file, limit)
        let bytes = meshPreviewBytes(file, grid)
        if not bytes or bytes > limit
        {
            return false
        }

        let streamed = ref .meshes[index]
        let memory = .reserveDecode(bytes)
        .waitForCook(streamed, not memory.hasValue())
        if streamed.waitingCook
        {
            streamed.stage = .Whole
            return true
        }

        .forget(streamed.request)
        streamed.stage = .Whole
        streamed.limitedCook = true
        let activity = .activity
        let generation = .cookGeneration
        let asset = file.terrain ? "Terrain" : streamed.profileName.toString()
        .cache?.noteLimitedMeshCook()
        var desc = Streaming.RequestDesc{priority: streamed.requested, cookMemory: memory, decodeFile: streamed.terrainFile,
                                         profileAsset: asset, profileType: .Mesh}
        if .prepareBounds
        {
            desc.meshBounds = cooking ? .Cooked : .Geometry
        }

        trackViewCook(ref desc, activity, .Meshes, false, generation)
        desc.decode = func|file, activity, generation, asset, cooking, grid|(context: *Streaming.DecodeContext) fail
        {
            reportViewActivity(activity, .Meshes, generation: generation)
            reportViewCook(activity, .Meshes, .Started, generation: generation)
            defer #fail reportViewCook(activity, .Meshes, context.isCancelled() ? .Cancelled : .Failed, generation: generation)
            try decodeMeshPreview(context, file, cooking, grid)
            reportViewCook(activity, .Meshes, .Failed, generation: generation)
            reportViewMeshLoadFailure(activity, asset, "Low RAM: coarse until reload", generation: generation)
        }

        streamed.request = .loader.request(desc)
        .owners.add(streamed.request.id(), index)
        return true
    }

    // Retires the buffers of a cancelled delivery or of an unfinished incremental upload.
    mtd retireGeometry(mesh: maybe *StreamedMesh, request: Streaming.Request)
    {
        for transfer in [ref .transfer, ref .baseTransfer] where transfer.request == request
        {
            if transfer.sequence
            {
                let bytes = transfer.buffers.bytes
                .reservedBytes += bytes
                .reservedWholeBytes += transfer.wholeBytes()
                .retiredUploads.add({sequence: transfer.sequence, bytes: bytes, whole: transfer.level == Whole})
            }

            transfer.release()
        }

        if mesh and mesh.uploadSequence and mesh.uploadRequest == request
        {
            .retiredUploads.add({sequence: mesh.uploadSequence, bytes: mesh.uploadBuffers.bytes,
                                 whole: mesh.uploadLevel == Whole})
            mesh.uploadBuffers.release(unwrap .transferDevice)
            mesh.uploadRequest  = {}
            mesh.uploadSequence = 0
        }
    }

    // Releases a request a primitive holds, and forgets its owner.
    mtd forget(request: Streaming.Request)
        where ends .loader
    {
        if request.isValid()
        {
            let owner = .owners.tryFind(request.id())
            .retireGeometry(owner ? ref .meshes[owner.value] : null, request)
            .owners.remove(request.id())
            .loader.release(request)
        }
    }

    mtd clearUploadRetry(index: u32)
    {
        let streamed = ref .meshes[index]
        let position = streamed.uploadRetry
        if not position
        {
            return
        }

        let last = .retryUploads.popBack()
        if position <= .retryUploads.count
        {
            .retryUploads[position - 1] = last
            .meshes[last.mesh].uploadRetry = position
        }

        streamed.uploadRetry = 0
    }

    // Releases every load of a primitive that is not resident. A queued delivery keeps its old
    // request handle and is skipped when the frame sees that the primitive no longer holds it.
    //
    // The loads leave in one batch, so none of them starts a read of another that is about to leave.
    mtd stop(index: u32)
    {
        let streaming = me
        .trackPublication(ref .meshes[index], {})
        .loader.batch(func|streaming, index|() { streaming.releaseLoads(index) })
    }

    mtd waitForCook(streamed: *StreamedMesh, waiting: bool)
    {
        if streamed.waitingCook == waiting
        {
            return
        }

        streamed.waitingCook = waiting
        .pendingCooks = waiting ? .pendingCooks + 1 : .pendingCooks - 1
    }

    mtd releaseLoads(index: u32)
        where ends .loader
    {
        let streamed = ref .meshes[index]
        .clearUploadRetry(index)
        .waitForCook(streamed, false)
        .forget(streamed.head)
        .forget(streamed.request)
        .releaseLookupRead(streamed)
        streamed.head          = {}
        streamed.preparingHead = {}
        streamed.request       = {}
        for ref level in streamed.levels
        {
            .forget(level.request)
            level.request   = {}
            level.ready     = false
            level.cutTicket = 0
        }

        for ref cluster in streamed.clusters.clusters where cluster.request.isValid()
        {
            .loader.release(cluster.request)
            cluster.request = {}
        }
    }

    mtd trackPublication(mesh: *StreamedMesh, publication: Cook.Publication)
    {
        if mesh.publication.state() != .Unqueued
        {
            .pendingPacks -= 1
        }

        mesh.publication = publication
        if publication.state() != .Unqueued
        {
            .pendingPacks += 1
        }
    }

    // Returns whether the receipt still controls how this mesh can request detail.
    mtd followPublication(index: u32)->bool
    {
        let mesh  = ref .meshes[index]
        let state = mesh.publication.state()
        if state == .Unqueued or state == .Pending
        {
            return state == .Pending
        }

        .trackPublication(mesh, {})
        if state == .CacheFull or state == .Failed
        {
            if mesh.awaitingClusters or (unwrap .cache).canReopenPublication()
            {
                mesh.awaitingClusters = false
                reportViewCook(.activity, .Meshes, .Unavailable, generation: .cookGeneration)
                let message = state == .CacheFull ? "Cache full: keeping resident LODs" :
                                                   "Cook not saved: keeping LODs"
                reportViewMeshLoadFailure(.activity, mesh.profileName.toString(), message, generation: .cookGeneration)
            }

            .keepCookedLevels(index)
            return true
        }

        if mesh.cook.paged
        {
            mesh.reopen = true
            .begin(index)
            return true
        }

        return false
    }

    // Cooks a primitive again from its ranges, when its pack is missing or is not the one it needs.
    // The ranges are used as they are when nothing is cooked on demand.
    mtd recook(index: u32)
    {
        let streamed = ref .meshes[index]
        streamed.cook.enabled = streamed.cook.enabled and .onDemand
        .stop(index)
        .loadWhole(index, streamed.cook.enabled)
    }

    // Cooks a primitive again when the pack it read is not one it can use, unless the pack is the
    // one its own cook just published: then it keeps the levels that cook delivered, so that a cook
    // whose pack cannot be read again is not repeated without end.
    mtd rejectPack(index: u32)
    {
        let streamed = ref .meshes[index]
        if streamed.localCook
        {
            let promoted = Cook.promotedPackPath(streamed.cookPath)
            if not promoted.isEmpty()
            {
                streamed.cookPath = promoted
                .source.reopen(streamed.cookPath)
                .requestHead(index, Streaming.Pack.Alignment)
                return
            }
        }

        if .keepEvictedLevels(index)
        {
            return
        }

        if .meshes[index].reopen
        {
            .keepCookedLevels(index)
        }
        else
        {
            .recook(index)
        }
    }

    // Falls back to the classic levels after cluster `cluster` failed to load as `request`. A read can fail for a moment only: the
    // clusters are read again after some plans, more after each failure, and no more after [[ClusterRetries]] of them.
    mtd clusterReadFailed(mesh: *StreamedMesh, cluster: u32, request: Streaming.Request)
    {
        mesh.clustersFailed = true
        mesh.clusterRetry   = 0
        if .loader.requestFailure(request).kind != .Read or mesh.clusterFailures >= ClusterRetries
        {
            return
        }

        mesh.clusterRetry    = .plans + (ClusterRetryPlans << mesh.clusterFailures)
        mesh.clusterFailures += 1
        mesh.clusterFailed   = cluster
        .clusterRetries      = true
    }

    // Lets the meshes whose wait is over read their clusters again.
    mtd retryClusters()
    {
        if not .clusterRetries
        {
            return
        }

        .clusterRetries = false
        for index in .active.items
        {
            let mesh = ref .meshes[index]
            if not mesh.clusterRetry
            {
                continue
            }

            if .plans < mesh.clusterRetry
            {
                .clusterRetries = true
                continue
            }

            mesh.clusterRetry = 0
            if mesh.pack and mesh.cuts
            {
                mesh.clustersFailed = false
                if not mesh.cookPath.isEmpty()
                {
                    .source.reopen(mesh.cookPath)
                }
            }
        }
    }

    // Keep an already drawable mesh when disk eviction removes the rest of its detail.
    // Future demand can cook file-backed levels in memory without displacing another pack.
    mtd keepEvictedLevels(index: u32)->bool
    {
        let streamed = ref .meshes[index]
        if not streamed.localCook or
           streamed.cookPath.isEmpty() or
           (not streamed.whole and streamed.resident >= streamed.levels.count) or
           File.exists(streamed.cookPath)
        {
            return false
        }

        streamed.awaitingClusters = false
        .keepCookedLevels(index)
        .retireLevelPack(streamed)
        reportViewCook(.activity, .Meshes, .Unavailable, generation: .cookGeneration)
        reportViewMeshLoadFailure(.activity, streamed.profileName, "Cook evicted: keeping LODs", generation: .cookGeneration)
        return true
    }

    // Transfers a ready prefix to the worker or prepares it inline on a synchronous device.
    mtd readHeader(index: u32)
    {
        let mesh = ref .meshes[index]
        let indices = mesh.eagerIndices ? mesh.eagerIndices : cast(u32, mesh.file!.indexCount)
        let request = mesh.head
        var header = MeshPackHeader{mesh: index, request: request, path: mesh.cookPath, localCook: mesh.localCook,
                                    cook: mesh.cook, indexCount: indices, cutsOnGpu: .cutsOnGpu}
        if let planner = .planner
        {
            .owners.remove(request.id())
            mesh.head = {}
            mesh.preparingHead = request
            planner.headers.waiting.add(#move header)
            return
        }

        let cache = .cache
        let source: Streaming.ISource = .source
        let files = cache ? cache.packFiles(header.path, source) : source
        header.prepare(ref .loader, files)
        .forget(request)
        mesh.head = {}
        .installHeader(ref header)
    }

    mtd installHeader(header: *MeshPackHeader)
    {
        let index = header.mesh
        let mesh  = ref .meshes[index]
        if header.prefixSize
        {
            .requestHead(index, header.prefixSize)
            return
        }

        if not header.pack
        {
            .rejectPack(index)
            return
        }

        Memory.delete(mesh.eager)
        mesh.eager = null

        // The layout can change when a warm pack replaces an earlier cooked fallback.
        if header.levels.count != mesh.levels.count
        {
            mesh.resident     = cast(u32, header.levels.count)
            mesh.recentLevels = {}
        }
        else
        {
            // These allocations survive the new header. Keep their measured costs.
            for level in mesh.resident until header.levels.count
            {
                header.levels[level].bytes = mesh.levels[level].bytes
            }
        }

        mesh.proxy         = proxyLevelOf(header.levels.toSlice(), mesh.proxyBound)
        mesh.target        = Math.min(mesh.resident, mesh.proxy)
        mesh.reopen        = false
        mesh.cuts          = not header.clusters.isEmpty()
        mesh.levelRevision += 1
        mesh.levels        = #move header.levels
        .retireLevelPack(mesh)
        mesh.pack   = header.pack
        header.pack = null
        if mesh.cuts and mesh.clusters.isEmpty()
        {
            mesh.clusters    = #move header.clusters
            mesh.topology    = #move header.topology
            mesh.rootBytes   = mesh.clusters.groups[mesh.clusters.root()].poolBytes
            .hasClusters     = true
            .clusterRevision += 1
            .newClusterHeaders.add(index)

            // The first classic detail request uses the new hierarchy's visibility.
            mesh.scale = 0
        }
        else if not mesh.clusters.isEmpty()
        {
            // The clusters on the GPU keep the hierarchy they came with: only a pack that holds the same one can feed it, and
            // such a pack, just read and checked, makes up for the failure of an earlier one.
            mesh.clustersFailed  = not mesh.cuts or not mesh.clusters.isSame(ref header.clusters)
            mesh.clusterRetry    = 0
            mesh.clusterFailures = 0
        }

        mesh.awaitingClusters = false
        mesh.stage = .Levels
        if let planner = .planner
        {
            planner.residencyRevision += 1
        }

        // The rotating demand slice may skip this mesh on the last service
        // step. Issue its first drawable level while the header is live.
        if mesh.resident == mesh.levels.count
        {
            .updateLevels(index, baseOnly: true)
        }
    }

    // Returns whether the streaming still owes work to the render thread or its loader.
    mtd const hasServiceWork()->bool
        => .pageUploads.chargedBytes or
           .pageUploads.exceedsIdle() or
           .loader.needsService() or
           .pendingPacks or
           .pendingCooks or
           .clusterFeedbackPending or
           .retirementPending or
           not .ready.isEmpty() or
           not .retryUploads.isEmpty() or
           .hasPendingPackRetirement() or
           not .retiredUploads.isEmpty()

    mtd const hasPendingPackRetirement()->bool
    {
        return not .retiredPacks.isEmpty() or (.planner?.retireWork.isPending() orelse false)
    }

    // Takes one pack whose loader requests and callbacks have drained.
    mtd takeIdleRetiredPack(borrowed: maybe *Streaming.Pack.Source = null)->maybe *Streaming.Pack.Source
    {
        for pack, index in .retiredPacks where pack != borrowed and pack.isIdle()
        {
            .retiredPacks.removeAt(index)
            return pack
        }

        return null
    }

    // Releases the source of the old pack after its outstanding reads.
    mtd retireLevelPack(streamed: *StreamedMesh)
        where .retiredPacks keeps streamed
        where ends .retiredPacks
    {
        if let pack = streamed.pack
        {
            if .planner or not pack.isIdle()
            {
                .retiredPacks.add(pack)
            }
            else
            {
                Memory.delete(pack)
            }

            streamed.pack = null
        }
    }

    // Retries the classic level from the source ranges. Keep the old source while its resident
    // cluster cut is still drawable. The replacement pack is published atomically.
    mtd levelsFailed(index: u32)
        where ends .retiredPacks
    {
        if .keepEvictedLevels(index)
        {
            return
        }

        let streamed = ref .meshes[index]
        if not .onDemand and (streamed.whole or streamed.resident < streamed.levels.count)
        {
            // The source has no simplified levels to draw in their place, and nothing may cook them.
            .keepCookedLevels(index)
            reportViewCook(.activity, .Meshes, .Unavailable, generation: .cookGeneration)
            reportViewMeshLoadFailure(.activity, streamed.profileName, "Unreadable LOD: keeping resident", generation: .cookGeneration)
            return
        }

        if not .onDemand
        {
            .retireLevelPack(streamed)
            .recook(index)
            return
        }

        .stop(index)
        if not streamed.cuts or streamed.clustersFailed
        {
            .retireLevelPack(streamed)
        }

        .loadWhole(index, true)
    }

    // Takes a load the loader delivered: an index to read, a level or a whole geometry to write.
    mtd deliver(request: Streaming.Request)
    {
        let owner = .owners.tryFind(request.id())
        if not owner
        {
            return
        }

        let index    = owner.value
        let streamed = ref .meshes[index]
        let ready    = .loader.state(request) == .Ready
        if request == streamed.head
        {
            if streamed.looking
            {
                if ready
                {
                    .readLookup(index)
                }
                else
                {
                    streamed.looking = false
                    if streamed.reopen
                    {
                        .keepCookedLevels(index)
                    }
                    else
                    {
                        // A lookup that failed has no key to publish under.
                        streamed.cook.enabled = false
                        .stop(index)
                        .loadWhole(index, false)
                    }
                }

                return
            }

            if ready
            {
                if let planner = .planner where planner.headers.waiting.count >= .slice(MeshHeaderQueue.FrameHeaders)
                {
                    planner.headers.deferred.pushBack(request)
                    return
                }

                .readHeader(index)
            }
            else
            {
                .rejectPack(index)
            }

            return
        }

        if request == streamed.request
        {
            if streamed.eagerIndices
            {
                .finishEagerMesh(index, request, ready)
                return
            }

            if ready
            {
                .ready.add(MeshDelivery{index, Whole, request})
            }
            else
            {
                .failedWhole(index, request)
            }

            return
        }

        for ref level, number in streamed.levels where level.request == request and not level.ready
        {
            if not ready
            {
                .levelsFailed(index)
                return
            }

            if streamed.cuts
            {
                // The pack's page ranges describe I/O, not the vertex, attribute and index
                // buffers of the merged cut. Learn the latter even if admission refuses it.
                catch
                {
                    let geometry = try geometryOf(.loader.data(request))
                    .recordLevelCost(streamed, cast(u32, number), geometry.view.byteCount())
                }
            }

            level.ready = true
            .ready.add(MeshDelivery{index, cast(u32, number), request})
            return
        }
    }

    mtd recordLevelCost(mesh: *StreamedMesh, level: u32, bytes: u64)
    {
        if mesh.levels[level].bytes == bytes
        {
            return
        }

        mesh.levels[level].bytes = bytes
        mesh.levelRevision += 1
        if let planner = .planner
        {
            planner.residencyRevision += 1
        }
    }
}
