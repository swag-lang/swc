#global public

using Core, Core.Math, Swag

internal impl Renderer
{
    // Releases the buffers of level entry `slot` and the storage entries made for them. A level
    // without bytes shares the buffers of another, the first cluster of its page, which owns them:
    // it only forgets them.
    mtd releaseLevel(slot: *GpuMeshLevel)
    {
        slot.visibility.release(.device)
        if slot.bytes
        {
            .device.destroyBuffer(slot.vertices)
            .device.destroyBuffer(slot.extras)
            .device.destroyBuffer(slot.indices)
            .meshLevelBytes -= slot.bytes
        }

        slot.distantCount = 0
        slot.vertices = {}
        slot.extras   = {}
        slot.indices  = {}
        slot.bytes    = 0
    }

    // Reports whether geometry no view asks for may leave to make room for others.
    mtd const isMeshMemoryTight()->bool => .meshAdmissionBytes() > .meshMemoryBudget - .meshMemoryBudget / 8

    // Returns resident geometry bytes, including scene uploads, streamed whole meshes and levels.
    mtd const meshResidentBytes()->u64
    {
        let whole = .meshStreaming ? .meshStreaming.wholeBytes : 0
        return .eagerMeshBytes + .meshLevelBytes + whole
    }

    // Counts the resident geometry and the space already promised to transfers.
    mtd const meshAdmissionBytes()->u64
    {
        let resident = .meshResidentBytes()
        if let streaming = .meshStreaming
        {
            return resident + streaming.reservedBytes + streaming.transfer.buffers.bytes + streaming.baseTransfer.buffers.bytes
        }

        return resident
    }

    // Page payload already counts in admission. The pool also commits memory for unused runs.
    mtd const meshCommittedBytes()->u64
    {
        return .meshAdmissionBytes() + (.clusterPages.totalCommittedBytes() - .clusterPages.payloadBytes)
    }

    mtd const clusterPoolLimit(allowance: u64)->u64
    {
        let other = .meshAdmissionBytes() - .clusterPages.payloadBytes
        return Math.min(allowance, .meshMemoryBudget - Math.min(.meshMemoryBudget, other))
    }

    mtd const meshUploadFits(bytes: u64, committed = false)->bool
    {
        let used = committed ? .meshCommittedBytes() : .meshAdmissionBytes()
        return used <= .meshMemoryBudget and bytes <= .meshMemoryBudget - used
    }

    // A transfer cancelled before submission still holds its allocation while the worker may use it.
    mtd collectRetiredMeshUploads(streaming: *MeshStreaming, device: *VulkanDevice)
    {
        var kept = 0_u64
        for upload in streaming.retiredUploads
        {
            if not device.streamDone(upload.sequence)
            {
                streaming.retiredUploads[kept] = upload
                kept += 1
                continue
            }

            if upload.page.chunk != ClusterPagePool.NoChunk
            {
                .clusterPages.release(.device, upload.page)
            }

            streaming.reservedBytes -= upload.bytes
            streaming.reservedWholeBytes -= upload.whole ? upload.bytes : 0
        }

        streaming.retiredUploads.resize(kept)
    }

    // Drops the resident levels of each primitive finer than the level its plan gives it, its
    // finest ones first: those the screen no longer needs (released), and those whose memory
    // the budget gives to levels more needed (evicted). The coarsest level is never dropped.
    mtd dropMeshLevels(streaming: *MeshStreaming)
    {
        for index in streaming.active.items
        {
            .dropMeshLevelsOf(streaming, ref streaming.meshes[index])
        }
    }

    mtd dropMeshLevelsOf(streaming: *MeshStreaming, streamed: *StreamedMesh)
    {
        if not streamed.levels.count or streamed.resident >= streamed.target
        {
            return
        }

        let gpu = ref .primitives[streamed.primitive]
        if gpu.levelCount != streamed.levels.count
        {
            return
        }

        if streamed.target == gpu.levelCount and .meshLevels[gpu.levelFirst + gpu.levelCount - 1].distantCount
        {
            .releaseLevel(ref .meshLevels[gpu.levelFirst + gpu.levelCount])
        }

        for level in streamed.resident until streamed.target
        {
            .releaseLevel(ref .meshLevels[gpu.levelFirst + level])
            if level < streamed.needed
            {
                streaming.released += 1
            }
            else
            {
                streaming.evicted += 1
            }
        }

        gpu.levelResident = streamed.target
        gpu.indexCount    = .meshLevels[gpu.levelFirst + streamed.target].indexCount
        streamed.resident = streamed.target
    }

    // Releases the classic levels of the primitive and withdraws it from the traced scene.
    // The packed pages have their own residency.
    mtd releaseLevels(primitive: u32, keepTraced = false)
        where ends .rayScene
    {
        if not keepTraced and .rayScene.uploaded and primitive < .rayScene.spans.count
        {
            .rayScene.withdraw(primitive)
        }

        let gpu = ref .primitives[primitive]
        if gpu.levelCount and .meshLevels[gpu.levelFirst + gpu.levelCount - 1].distantCount
        {
            .releaseLevel(ref .meshLevels[gpu.levelFirst + gpu.levelCount])
        }

        for level in gpu.levelCount
        {
            .releaseLevel(ref .meshLevels[gpu.levelFirst + level])
        }

        gpu.levelCount    = 0
        gpu.levelResident = 0
        gpu.indexCount    = 0
    }

    // Room for the next operation, allowing one small upload with very small budgets.
    mtd const meshUploadRoom(spent: u64)->u64
    {
        let budget = .meshFrameUpload()
        return spent ? budget - Math.min(spent, budget) : Math.max(budget, MeshStreaming.MinUploadBytes)
    }

    // Bytes of geometry this frame writes. A slow frame writes more, within what the staging
    // memory of a few frames holds, or a scene that draws slowly would also load slowly.
    mtd const meshFrameUpload()->u64
    {
        let pace = .meshStreaming ? Math.min(.meshStreaming.pace, MeshStreaming.MaxUploadPace) : 1
        return cast(u64, cast(f64, .meshUploadBudget) * pace)
    }

    // What the cluster pages count as already written after `spent` bytes of levels. A level larger
    // than the budget fills several whole frames, and a large scene has one waiting at all times:
    // a quarter of each frame stays for the pages, which hold their staging memory until then.
    mtd const meshPageSpent(spent: u64)->u64
    {
        let budget = .meshFrameUpload()
        return Math.min(spent, budget - budget / 4)
    }

    // Writes a geometry now if it fits. A geometry larger than an empty frame's budget
    // can reserve the transfer slot, then uses whatever room subsequent frames leave it.
    mtd uploadMeshGeometry(streaming: *MeshStreaming, delivery: MeshDelivery, level: u32, view: GeometryView, spent: *u64, urgent = false)->GeometryBuffers fail
        where streaming keeps me
        where ends streaming
    {
        let mesh = ref streaming.meshes[delivery.mesh]
        if mesh.uploadSequence
        {
            let device = expect cast(*VulkanDevice, .device)
            if mesh.uploadRequest == delivery.request and mesh.uploadLevel == level
            {
                if not device.streamDone(mesh.uploadSequence)
                {
                    return {}
                }

                let buffers = mesh.uploadBuffers
                streaming.reservedBytes -= buffers.bytes
                streaming.reservedWholeBytes -= level == MeshStreaming.Whole ? buffers.bytes : 0
                mesh.uploadBuffers  = {}
                mesh.uploadSequence = 0
                mesh.uploadRequest  = {}
                return buffers
            }

            streaming.retireGeometry(mesh, mesh.uploadRequest)
        }

        let room = .meshUploadRoom(deref spent)
        if room < 4
        {
            return {}
        }

        // A delivery keeps its buffers if its priority changes while the upload is partial.
        var transfer = ref streaming.transfer
        if streaming.baseTransfer.matches(delivery.request, level) or
           (urgent and transfer.request.isValid() and not transfer.matches(delivery.request, level))
        {
            transfer = ref streaming.baseTransfer
        }

        let continuing = transfer.matches(delivery.request, level)
        let bytes      = view.byteCount()
        let partial    = continuing or bytes > room
        if partial and not continuing and
           (bytes <= .meshUploadRoom(0) or transfer.request.isValid())
        {
            return {}
        }

        var vulkan: maybe *VulkanDevice
        if .device is VulkanDevice as device where device.capturesTransfers()
        {
            if not device.canQueueStreamTransfer()
            {
                return {}
            }

            vulkan = device
            try keepStreamRead(device, ref streaming.loader, delivery.request)
        }

        var buffers: GeometryBuffers
        if not partial
        {
            var written = 0_u64
            defer
            {
                deref spent     += written
                streaming.bytes += written
            }

            buffers = try .createGeometry(view, written: ref written)
        }
        else
        {
            if not continuing
            {
                transfer.buffers = try .createGeometry(view, initialize: false)
                transfer.device  = .device
                transfer.request = delivery.request
                transfer.level   = level
            }

            if vulkan
            {
                transfer.sequence = vulkan.transferSequence()
            }

            catch transfer.write(view, room, spent, ref streaming.bytes) as error
            {
                if not transfer.progress and Gpu.isMemoryExhaustion(error)
                {
                    transfer.release()
                }

                fail error
            }
            if transfer.progress != transfer.buffers.bytes
            {
                return {}
            }

            buffers        = transfer.buffers
            deref transfer = {}
        }

        if vulkan
        {
            streaming.transferDevice = .device
            mesh.uploadBuffers       = buffers
            mesh.uploadRequest       = delivery.request
            mesh.uploadLevel         = level
            mesh.uploadSequence      = vulkan.transferSequence()
            streaming.reservedBytes += buffers.bytes
            streaming.reservedWholeBytes += level == MeshStreaming.Whole ? buffers.bytes : 0
            return {}
        }

        return buffers
    }

    // A level already filling its buffers spends no new bytes. If the budget shrinks, keep
    // the request for a later attempt and let its old buffers retire before spending their bytes.
    private mtd admitMeshRefinement(streaming: *MeshStreaming, mesh: *StreamedMesh, delivery: MeshDelivery, level: u32, bytes: u64)->bool
    {
        if streaming.transfer.matches(delivery.request, level) or
           streaming.baseTransfer.matches(delivery.request, level) or
           (mesh.uploadSequence and mesh.uploadRequest == delivery.request and mesh.uploadLevel == level)
        {
            if .meshUploadFits(0, committed: true)
            {
                return true
            }

            streaming.retireGeometry(mesh, delivery.request)
            return false
        }

        return .meshUploadFits(bytes, committed: true)
    }

    // Writes a ready level, a whole geometry, or the next levels of a cold cook. A partial
    // transfer keeps its request and only publishes complete levels, coarsest first.
    mtd writeDelivery(streaming: *MeshStreaming, delivery: MeshDelivery, spent: *u64, baseOnly: bool, urgent = false) fail
    {
        if .meshUploadRoom(deref spent) < 4
        {
            return
        }

        let streamed = ref streaming.meshes[delivery.mesh]
        if delivery.level != MeshStreaming.Whole
        {
            let slot     = ref streamed.levels[delivery.level]
            let data = streaming.loader.data(slot.request)
            let geometry = try geometryOf(data)
            if delivery.level < streamed.proxy and
               ((streaming.planner and delivery.level < streamed.target) or
                not .admitMeshRefinement(streaming, streamed, delivery, delivery.level, geometry.view.byteCount()))
            {
                return
            }

            var upload = geometry.view
            var deviation = 0_f32
            if streaming.prepareBounds and not streamed.clusters.isEmpty() and delivery.level + 1 == streamed.levels.count
            {
                let start = cast(u64, upload.indices.buffer) - cast(u64, data.buffer)
                let end = start + upload.indices.count * #sizeof(u32)
                if data.count > end + #sizeof(f32)
                {
                    Memory.copy(ref deviation, data.buffer + data.count - #sizeof(f32), #sizeof(f32))
                    upload.indices = Swag.makeSlice(upload.indices.buffer, (data.count - start - #sizeof(f32)) / #sizeof(u32))
                }
            }

            let buffers = try .uploadMeshGeometry(streaming, delivery, delivery.level, upload, spent, urgent)
            if buffers.vertices.isValid()
            {
                let bounds = streaming.prepareBounds ? streaming.loader.meshDrawBounds(slot.request) : null
                let profile = streaming.loader.readyProfile(slot.request, "Publish streamed mesh level")
                .publishMeshLevel(streamed, delivery.level, geometry.view, geometry.head, buffers, bounds, ref streaming.loader, slot.request)
                let gpu = ref .primitives[streamed.primitive]
                let base = ref .meshLevels[gpu.levelFirst + delivery.level]
                base.distantCount = cast(u32, upload.indices.count - geometry.view.indices.count)
                base.distantError = base.error + deviation
                if base.distantCount and gpu.levelCapacity > gpu.levelCount
                {
                    .meshLevels[gpu.levelFirst + gpu.levelCount] = GpuMeshLevel{vertices: base.vertices, extras: base.extras, indices: base.indices,
                        indexCount: base.distantCount, firstIndex: base.indexCount, error: base.distantError, drawBounds: base.drawBounds}
                }
                else
                {
                    base.distantCount = 0
                }
                profile.finish()
                streaming.forget(slot.request)
                slot.request = {}
                slot.ready   = false
            }

            return
        }

        let data = streaming.loader.data(streamed.request)
        if not streamed.cook.enabled
        {
            let geometry = try geometryOf(data)
            let buffers  = try .uploadMeshGeometry(streaming, delivery, MeshStreaming.Whole, geometry.view, spent, urgent)
            if not buffers.vertices.isValid()
            {
                return
            }

            .primitives[streamed.primitive].center = geometry.head.center
            if .imageStreaming and streamed.primitive < .imageStreaming.texelScales.count
            {
                .imageStreaming.texelScales[streamed.primitive] = geometry.head.texelScales
            }

            let bounds = streaming.prepareBounds ? streaming.loader.meshDrawBounds(delivery.request) : null
            let profile = streaming.loader.readyProfile(delivery.request, "Publish streamed mesh")
            .publishGeometry(streamed.primitive, geometry.view, buffers, bounds)
            profile.finish()
            if streamed.scatterAnchorQuads
            {
                let side = cast(u64, streamed.scatterAnchorQuads) + 1
                let samples = geometry.view.vertices[until side * side]
                streamed.scatterAnchorHeights.resize(samples.count)
                for vertex, index in samples
                {
                    streamed.scatterAnchorHeights[index] = vertex.position.y
                }
            }

            if streamed.proxyBound >= 0 and .rayScene.uploaded
            {
                .rayScene.stage(streamed.primitive, geometry.view, 0, streamed.proxyBound, ref streaming.loader, delivery.request)
            }

            streamed.wholeBytes  = buffers.bytes
            streaming.wholeBytes += buffers.bytes
            streamed.whole       = true
        }
        else
        {
            let cooked = try cookedLevelsOf(data)
            if streamed.cookedDelivery != delivery.request
            {
                // Keep the old level layout drawable while the replacement base is in flight.
                let base     = cast(u32, cooked.levels.count - 1)
                let geometry = try geometryOf(cooked.parts[0])
                let buffers  = try .uploadMeshGeometry(streaming, delivery, base, geometry.view, spent, urgent)
                if not buffers.vertices.isValid()
                {
                    return
                }

                var levels: Array!{StreamedMeshLevel}
                for part in cooked.levels.count
                {
                    let level = cooked.levels[cooked.levels.count - 1 - part]
                    levels.add(StreamedMeshLevel{error: level.error, indexCount: level.indexCount, bytes: level.bytes})
                }

                .releaseLevels(streamed.primitive, keepTraced: streamed.proxyBound >= 0)
                streamed.proxy          = proxyLevelOf(levels.toSlice(), streamed.proxyBound)
                streamed.traced         = false
                streamed.levelRevision  += 1
                streamed.levels         = #move levels
                streamed.recentLevels   = {}
                streamed.resident       = cast(u32, streamed.levels.count)
                streamed.cookedDelivery = delivery.request
                let bounds = streaming.prepareBounds ? streaming.loader.meshDrawBounds(delivery.request) : null
                let profile = streaming.loader.readyProfile(delivery.request, "Publish streamed mesh level")
                .publishMeshLevel(streamed, base, geometry.view, geometry.head, buffers, bounds, ref streaming.loader, delivery.request)
                profile.finish()
            }

            streamed.awaitingClusters = cooked.pagedPack and not streamed.packless
            let wanted = streaming.wantedLevel(streamed)
            for level in reversed(streamed.resident)
            {
                let part = cooked.levels.count - 1 - level
                if part >= cooked.parts.count or
                   (level < streamed.proxy and (baseOnly or .streamTrim != .None or streamed.awaitingClusters or level < wanted))
                {
                    break
                }

                if .meshUploadRoom(deref spent) < 4
                {
                    return
                }

                let geometry = try geometryOf(cooked.parts[part])
                if level < streamed.proxy and not .admitMeshRefinement(streaming, streamed, delivery, cast(u32, level), geometry.view.byteCount())
                {
                    break
                }

                var failure: Swag.Error
                let buffers = catch .uploadMeshGeometry(streaming, delivery, cast(u32, level), geometry.view, spent) into failure orelse GeometryBuffers{}
                if not failure.isEmpty()
                {
                    let error = unwrap failure.value()
                    if level < streamed.proxy and Gpu.isMemoryExhaustion(error)
                    {
                        break
                    }

                    fail error
                }

                if not buffers.vertices.isValid()
                {
                    return
                }

                let bounds = streaming.prepareBounds ? streaming.loader.meshDrawBounds(delivery.request, part) : null
                let profile = streaming.loader.readyProfile(delivery.request, "Publish streamed mesh level")
                .publishMeshLevel(streamed, cast(u32, level), geometry.view, geometry.head, buffers, bounds, ref streaming.loader, delivery.request)
                profile.finish()
            }
        }

        let publication = streaming.loader.publication(delivery.request)
        streamed.stage = .Resident
        streaming.forget(streamed.request)
        streamed.request = {}
        if streamed.cook.enabled and not streamed.packless
        {
            if publication.state() != .Unqueued
            {
                streaming.trackPublication(streamed, publication)
                discard streaming.followPublication(delivery.mesh)
            }
            else if not streamed.pack
            {
                streaming.keepCookedLevels(delivery.mesh)
            }
        }
    }

    mtd const meshUploadHeadroom()->u64
    {
        return .meshMemoryBudget - Math.min(.meshCommittedBytes(), .meshMemoryBudget)
    }

    mtd const meshDeviceHeadroom()->u64
    {
        if .device is VulkanDevice as device
        {
            return device.availableMemory()
        }

        let budget = .deviceMemory.localBudget()
        return budget - Math.min(.deviceMemory.localUsage(), budget)
    }

    // Let queued reads use the staging of a refused destination. The source or pack can replay
    // this load when device or mesh headroom grows. Eager cook input cannot be reopened here.
    mtd releaseBlockedMeshDelivery(streaming: *MeshStreaming, delivery: MeshDelivery, error: any)
    {
        let mesh = ref streaming.meshes[delivery.mesh]
        if mesh.uploadRetry or
           (delivery.level == MeshStreaming.Whole and (not mesh.file or mesh.eagerIndices)) or
           not streaming.loader.holdsStalledReadStaging(delivery.request)
        {
            return
        }

        var retry = MeshUploadRetry{delivery.mesh, delivery.level, .meshUploadHeadroom(), .meshDeviceHeadroom()}
        retry.heapMask = Gpu.allocationFailureHeaps(error) & ((1_u32 << .deviceMemory.heapCount) - 1)
        for heap, index in .deviceMemory.heaps[until .deviceMemory.heapCount] where retry.heapMask & (1_u32 << cast(u32, index))
        {
            retry.heapRoom[index] = meshHeapRoom(heap)
        }

        streaming.retryUploads.add(retry)
        mesh.uploadRetry = cast(u32, streaming.retryUploads.count)
        streaming.forget(delivery.request)
        if delivery.level == MeshStreaming.Whole
        {
            mesh.request = {}
        }
        else
        {
            let slot = ref mesh.levels[delivery.level]
            slot.request = {}
            slot.ready   = false
        }
    }

    private func meshHeapRoom(heap: Gpu.DeviceMemoryHeap)->u64 => heap.budget - Math.min(heap.budget, heap.usage)

    private mtd const hasMeshRetryRoom(retry: *const MeshUploadRetry, meshRoom, deviceRoom: u64)->bool
    {
        if retry.heapMask
        {
            for heap, index in .deviceMemory.heaps[until .deviceMemory.heapCount] where retry.heapMask & (1_u32 << cast(u32, index))
            {
                if meshHeapRoom(heap) > retry.heapRoom[index]
                {
                    return true
                }
            }

            // Measured room on another heap cannot satisfy this allocation.
            if .deviceMemory.measured
            {
                return false
            }
        }

        return meshRoom > retry.meshRoom or deviceRoom > retry.deviceRoom
    }

    mtd retryBlockedMeshUploads(streaming: *MeshStreaming)
    {
        if streaming.retryUploads.isEmpty()
        {
            return
        }

        // A release can make a read eligible during the previous batch. Let that read take
        // its place before a larger retry can consume the staging budget again.
        let loads = streaming.loader.stats()
        if loads.queued and not loads.reading and not loads.decoding
        {
            return
        }

        let meshRoom   = .meshUploadHeadroom()
        let deviceRoom = .meshDeviceHeadroom()
        for _ in Math.min(streaming.retryUploads.count, 16)
        {
            streaming.nextUploadRetry %= streaming.retryUploads.count
            let retry = ref streaming.retryUploads[streaming.nextUploadRetry]
            if not .hasMeshRetryRoom(retry, meshRoom, deviceRoom)
            {
                streaming.nextUploadRetry += 1
                continue
            }

            let meshIndex = retry.mesh
            let level     = retry.level
            streaming.clearUploadRetry(meshIndex)
            let mesh = ref streaming.meshes[meshIndex]
            if level == MeshStreaming.Whole and mesh.stage == .Whole and not mesh.request.isValid()
            {
                streaming.loadWhole(meshIndex, mesh.wholeCooking, retry: mesh.retriedRead)
            }
            else
            {
                streaming.updateLevels(meshIndex)
            }

            // One return to the loader leaves headroom for independent work and gives it a new sample.
            return
        }
    }

    // Eager geometry takes its share before the classic planner budgets the streamed levels.
    mtd const meshPlanBudget()->u64 => .meshMemoryBudget - Math.min(.meshMemoryBudget, .eagerMeshBytes)

    // Collects ready mesh deliveries and drops levels outside the current plan.
    #[Swag.Discardable]
    mtd prepareMeshUploads(streaming: *MeshStreaming, trim: bool)->bool
    {
        .retryBlockedMeshUploads(streaming)
        let memoryBudget = trim ? 0_u64 : .meshPlanBudget()
        if let planner = streaming.planner
        {
            return .prepareMeshPlan(streaming, planner, memoryBudget)
        }

        streaming.loader.batch(func|streaming, memoryBudget|()
        {
            streaming.delivered.clear()
            streaming.loader.pump(ref streaming.delivered)
            for request in streaming.delivered
            {
                streaming.deliver(request)
            }

            streaming.plan(memoryBudget)
            streaming.followDemand()
        })

        .dropMeshLevels(streaming)
        if let pack = streaming.takeIdleRetiredPack()
        {
            Memory.delete(pack)
        }

        return true
    }

    mtd const pendingMeshUpload(delivery: MeshDelivery)->bool
    {
        let streamed = ref (unwrap .meshStreaming).meshes[delivery.mesh]
        if delivery.level == MeshStreaming.Whole
        {
            return streamed.request == delivery.request
        }

        return delivery.level < streamed.levels.count and streamed.levels[delivery.level].request == delivery.request
    }
}
