#global internal

using Core, Core.Math, Swag

internal impl RayScene
{
    // Small copies finish on the caller. Large copies of resident geometry run on the
    // same worker pool that builds proxies.
    private const ProxyCopyLimit = 2 * 1024 * 1024_u64

    private mtd const proxyGrowthPlan(proxy: *const StagedProxy)->ProxyGrowthPlan
    {
        var result: ProxyGrowthPlan
        let nodes = .blasNodes.count + proxy.nodes.count
        if nodes > .blasNodes.capacity
        {
            result.nodes = Math.max(nodes, .blasNodes.capacity * 2)
            result.copiedBytes += .blasNodes.count * #sizeof(Gpu.BvhNode)
        }

        let vertices = .vertices.count + proxy.vertices.count
        if vertices > .vertices.capacity
        {
            result.vertices = Math.max(vertices, .vertices.capacity * 2)
            result.copiedBytes += .vertices.count * #sizeof(TracedVertex)
        }

        let triangles = .triangles.count + proxy.triangles.count
        if triangles > .triangles.capacity
        {
            result.triangles = Math.max(triangles, .triangles.capacity * 2)
            result.copiedBytes += .triangles.count * #sizeof(TracedTriangle)
        }
        return result
    }

    private mtd startProxyGrowth(plan: ProxyGrowthPlan)
    {
        let growth = Memory.new!{ProxyStorageGrowth}()
        // Keep allocator calls on the renderer. The worker only fills the reserved ranges.
        if plan.nodes
        {
            growth.nodes.allocator = .blasNodes.allocator
            growth.nodes.reserve(plan.nodes)
            growth.sourceNodes = .blasNodes.toSlice()
        }

        if plan.vertices
        {
            growth.vertices.allocator = .vertices.allocator
            growth.vertices.reserve(plan.vertices)
            growth.sourceVertices = .vertices.toSlice()
        }

        if plan.triangles
        {
            growth.triangles.allocator = .triangles.allocator
            growth.triangles.reserve(plan.triangles)
            growth.sourceTriangles = .triangles.toSlice()
        }

        .proxyGrowth = growth
        growth.work.submit(func|growth|()
        {
            if not growth.cancelled.isRaised()
            {
                growth.nodes.add(growth.sourceNodes)
            }
            if not growth.cancelled.isRaised()
            {
                growth.vertices.add(growth.sourceVertices)
            }
            if not growth.cancelled.isRaised()
            {
                growth.triangles.add(growth.sourceTriangles)
            }
        })
    }

    private mtd finishProxyGrowth()->bool
    {
        if let growth = .proxyGrowth
        {
            if growth.work.isPending()
            {
                return false
            }

            if not .staged.isEmpty()
            {
                if growth.nodes.capacity
                {
                    .blasNodes = #move growth.nodes
                }
                if growth.vertices.capacity
                {
                    .vertices = #move growth.vertices
                }
                if growth.triangles.capacity
                {
                    .triangles = #move growth.triangles
                }
            }

            Memory.delete(growth)
            .proxyGrowth = null
        }
        return true
    }

    private const ProxyAppendLimit = 8 * 1024 * 1024_u64

    private func proxyAppendBytes(proxy: *const StagedProxy)->u64
        => proxy.vertices.count * #sizeof(TracedVertex) +
           proxy.nodes.count * #sizeof(Gpu.BvhNode) +
           proxy.triangles.count * #sizeof(TracedTriangle)

    // Write only to reserved slots beyond the published counts. The renderer leaves those
    // allocations alone until the worker has finished, so focus can still read the prefix.
    private mtd startProxyAppend(proxy: *StagedProxy)
    {
        .blasNodes.grow(.blasNodes.count + proxy.nodes.count)
        .vertices.grow(.vertices.count + proxy.vertices.count)
        .triangles.grow(.triangles.count + proxy.triangles.count)

        let firstNode     = cast(u32, .blasNodes.count)
        let firstVertex   = cast(u32, .vertices.count)
        let firstTriangle = cast(u32, .triangles.count)
        let nodes         = .blasNodes.storage() + firstNode
        let vertices      = .vertices.storage() + firstVertex
        let triangles     = .triangles.storage() + firstTriangle
        .proxyAppend = proxy
        proxy.work.submit(func|proxy, nodes, vertices, triangles, firstNode, firstVertex, firstTriangle|()
        {
            if proxy.cancelled.isRaised()
            {
                return
            }

            Memory.copy(vertices, proxy.vertices.storage(), proxy.vertices.count * #sizeof(TracedVertex))
            Memory.copy(nodes, proxy.nodes.storage(), proxy.nodes.count * #sizeof(Gpu.BvhNode))
            Memory.copy(triangles, proxy.triangles.storage(), proxy.triangles.count * #sizeof(TracedTriangle))
            rebaseProxyData(Swag.makeSlice(nodes, proxy.nodes.count),
                            Swag.makeSlice(triangles, proxy.triangles.count),
                            firstNode, firstVertex, firstTriangle)
        })
    }

    private mtd cancelProxyAppend()
    {
        if let proxy = .proxyAppend
        {
            proxy.cancelled.raise()
            proxy.work.wait()
            .proxyAppend = null
        }
    }

    // Amortize rebuilding the placement hierarchy over enough frames to
    // fit the streaming share. Departures and the final batch never wait.
    // After publication, `entered` and `left` list the primitives added and removed.
    mtd update(device: IDevice, moreComing: maybe func||()->bool = null, asyncTransfer: bool = false, profile: maybe *ProfileSnapshot = null, budget: StreamingFrameBudget = {})->bool fail
    {
        if let proxy = .proxyAppend
        {
            if proxy.work.isPending()
            {
                return false
            }

            if proxy.cancelled.isRaised()
            {
                .proxyAppend = null
            }
        }

        .reapRetired()
        if not .finishProxyGrowth()
        {
            return false
        }

        var clock: Time.Stopwatch
        if .pendingUpload
        {
            clock.start()
            if let compaction = .proxyCompaction
            {
                if compaction.work.isPending()
                {
                    return false
                }

                .publishCompaction(compaction)
                Memory.delete(compaction)
                .proxyCompaction = null
            }
            return try .publishProxies(device, clock, asyncTransfer, profile)
        }

        .entered.clear()
        .left.clear()
        var first = 0_u64
        while first < .staged.count and .staged[first].work.isPending()
        {
            first += 1
        }

        if first == .staged.count
        {
            .readySinceNs = 0
            if .leaving.isEmpty()
            {
                return false
            }
        }

        let canCopyAsync = asyncTransfer and device is VulkanDevice and Swag.workerCount() != 0
        let prepared = .proxyAppend
        if first < .staged.count and .leaving.isEmpty()
        {
            if budget.startNs and not .readySinceNs
            {
                .readySinceNs = budget.startNs
            }

            // Start the storage copy during the batch's coalescing interval.
            if canCopyAsync and not prepared
            {
                let proxy = .staged[first]
                let plan = .proxyGrowthPlan(proxy)
                if plan.copiedBytes > ProxyCopyLimit
                {
                    .startProxyGrowth(plan)
                    return false
                }

                if proxyAppendBytes(proxy) > ProxyAppendLimit
                {
                    .startProxyAppend(proxy)
                    return false
                }
            }

            let interval = Math.max(budget.frameNs, .placementNs / StreamingFrameBudget.GpuFrameShare)
            if budget.startNs and cast(f64, budget.startNs - .readySinceNs) < interval and
               (not moreComing or moreComing())
            {
                return false
            }
        }

        clock.start()
        .publishedGeometry = .stats()
        .preparedPlacement = 0
        .keptNodes         = .blasNodes.count
        .keptVertices      = .vertices.count
        .keptTriangles     = .triangles.count
        for primitive in .leaving
        {
            .remove(primitive)
        }

        // The worker wrote this proxy at the current ends of the arrays. Publish its
        // new counts before adding other ready proxies to those arrays.
        if let proxy = prepared
        {
            .proxyAppend = null
            for active, index in .staged where active == proxy
            {
                .staged.removeAtOrdered(index)
                break
            }

            .stagedTriangles -= proxy.counted
            .insert(proxy, copied: true)
            Memory.delete(proxy)
        }

        // Keep the relative order of ready proxies. A pending hierarchy does not
        // hold up another primitive, and the budget admits at least one ready proxy.
        var admitted      = prepared != null
        var readyLeft     = false
        var pausedForCopy = false
        var kept          = first
        for index in first until .staged.count
        {
            let proxy   = .staged[index]
            let pending = proxy.work.isPending()
            if canCopyAsync and not pending and not pausedForCopy
            {
                pausedForCopy = proxyAppendBytes(proxy) > ProxyAppendLimit or .proxyGrowthPlan(proxy).copiedBytes > ProxyCopyLimit
            }
            if pending or pausedForCopy or (admitted and not budget.hasRoom())
            {
                .staged[kept] = proxy
                kept          += 1
                readyLeft     = readyLeft or not pending
                continue
            }

            .stagedTriangles -= proxy.counted
            .insert(proxy)
            Memory.delete(proxy)
            admitted = true
        }

        .staged.removeAtOrdered(kept, .staged.count - kept)
        .leaving.clear()
        if not readyLeft
        {
            .readySinceNs = 0
        }

        // Departed proxies are dropped once they hold as many triangles as the live ones.
        let streamedTriangles = .triangles.count - .baseTriangles
        .compacted     = false
        .pendingUpload = true
        if .garbage and .garbage * 2 >= streamedTriangles
        {
            .compact(canCopyAsync)
            if .proxyCompaction
            {
                return false
            }
        }

        return try .publishProxies(device, clock, asyncTransfer, profile)
    }

    // Replays an interrupted GPU publication without consuming the next CPU batch.
    mtd publishProxies(device: IDevice, clock: Time.Stopwatch, asyncTransfer: bool, profile: maybe *ProfileSnapshot)->bool fail
    {
        let nodes     = .compacted ? .baseNodes : .keptNodes
        let vertices  = .compacted ? .baseVertices : .keptVertices
        let triangles = .compacted ? .baseTriangles : .keptTriangles
        if device is VulkanDevice as vulkan where asyncTransfer
        {
            if not (try .transferProxies(vulkan, nodes * 2, vertices * 3, triangles, profile))
            {
                return false
            }
        }
        else
        {
            try .blasNodeArray.writeGrowing(device, elementsOf(.blasNodes.toSlice()), nodes * 2)
            try .vertexArray.write(device, elementsOf(.vertices.toSlice()), device.features().maxStorageBufferBytes, kept: vertices * 3, growing: true)
            try .triangleArray.writeGrowing(device, elementsOf(.triangles.toSlice()), triangles)
            try .primitiveArray.write(device, elementsOf(.primitives.toSlice()))
        }

        .pendingUpload        = false
        .releaseFocusGeometry()
        .primitivesChanged    = .primitivesChanged or .hasVariant
        .counters.compactions += cast(u32, .compacted)
        .revision             += 1
        .counters.updates     += 1
        .counters.lastUpdate  = clock.elapsedMicroseconds()
        .counters.updateTime  += .counters.lastUpdate
        return true
    }

    mtd releaseProxyTransfer(device: IDevice)
    {
        .pendingNodes.release(device)
        .pendingVertices.release(device)
        .pendingTriangles.release(device)
        .pendingPrimitives.release(device)
        .proxyTransfer      = 0
        .proxyTransferWork  = {}
        .proxyTransferBytes = 0
    }

    mtd transferProxies(device: *VulkanDevice, nodes, vertices, triangles: u64, profile: maybe *ProfileSnapshot)->bool fail
    {
        if .proxyTransfer
        {
            if not device.streamDone(.proxyTransfer)
            {
                return false
            }

            .blasNodeArray.publishSnapshot(device, ref .pendingNodes)
            .triangleArray.publishSnapshot(device, ref .pendingTriangles)
            .primitiveArray.publishSnapshot(device, ref .pendingPrimitives)
            if .pendingVertices.data.buffer.isValid()
            {
                .vertexArray.release(device)
                .vertexArray     = #move .pendingVertices
                .pendingVertices = {}
            }

            .proxyTransferWork.finish(bytes: .proxyTransferBytes, transfer: true)
            .proxyTransfer      = 0
            .proxyTransferWork  = {}
            .proxyTransferBytes = 0
            return true
        }

        if not device.canQueueStreamTransfer()
        {
            return false
        }

        let work = profile?.beginWork("Transfer traced proxy geometry") orelse ProfileWork{}
        device.setTransferCapture(true)
        defer
        {
            device.setTransferCapture(false)
            device.sealStreamBatch()
        }

        // If admission stops after a prefix was queued, its buffers retire through that
        // ticket and the CPU geometry can be retried on a later frame.
        catch
        {
            defer #fail .releaseProxyTransfer(device)

            // Until the ticket completes, the published primitive table only points at the prefix.
            let appendOnly = not .compacted
            let vertexData = elementsOf(.vertices.toSlice())
            try .pendingNodes.writeSnapshot(device, ref .blasNodeArray, elementsOf(.blasNodes.toSlice()), nodes, appendOnly)
            try .pendingTriangles.writeSnapshot(device, ref .triangleArray, elementsOf(.triangles.toSlice()), triangles, appendOnly)
            if appendOnly and vertexData.count <= .vertexArray.data.count
            {
                if vertices < vertexData.count
                {
                    try .vertexArray.data.writeAt(device, vertices, vertexData[vertices until vertexData.count])
                }
            }
            else
            {
                try .pendingVertices.write(device, vertexData, device.features().maxStorageBufferBytes, kept: vertices, source: .vertexArray.data.buffer, headroom: appendOnly ? ElementArray.SnapshotHeadroom : 0)
            }

            // New catalog records may grow this array while the batch is in flight.
            let bytes = Swag.makeSlice(cast([*] const u8, unwrap .primitives.buffer), .primitives.count * #sizeof(TracedPrimitive))
            .pendingPrimitives.concurrentRead = .primitiveArray.concurrentRead
            try .pendingPrimitives.replace(device, bytes.count / #sizeof(Vector4), try device.keepStreamPayload(bytes))
            .proxyTransfer     = device.transferSequence()
            .proxyTransferWork = work
            let copiedNodes     = .blasNodes.count * 2 - (.pendingNodes.buffer.isValid() ? 0 : nodes)
            let copiedVertices  = vertexData.count - (.pendingVertices.data.buffer.isValid() ? 0 : vertices)
            let copiedTriangles = .triangles.count - (.pendingTriangles.buffer.isValid() ? 0 : triangles)
            .proxyTransferBytes = (copiedNodes + copiedVertices + copiedTriangles) * #sizeof(Vector4) + bytes.count
        } as error
        {
            if not (error is GpuMemoryBudgetError)
            {
                fail error
            }
        }

        return false
    }

    // Keep the first published value if this row changes more than once.
    mtd keepFocusPrimitive(primitive: u32)
    {
        if not .tlasNodes.isEmpty()
        {
            discard .focusPrimitives.add(primitive, .primitives[primitive], updateValue: false)
        }
    }

    private mtd releaseFocusGeometry()
    {
        .focusPrimitives.clear()
        .focusNodes.free()
        .focusVertices.free()
        .focusTriangles.free()
    }

    mtd const focusGeometry()->RayFocusGeometry
    {
        var result: RayFocusGeometry
        result.primitives = .primitives.toSlice()
        result.previous   = .pendingUpload ? ref .focusPrimitives : null
        if .pendingUpload and .compacted
        {
            result.nodes     = .focusNodes.toSlice()
            result.vertices  = .focusVertices.toSlice()
            result.triangles = .focusTriangles.toSlice()
        }
        else
        {
            result.nodes     = .blasNodes.toSlice()
            result.vertices  = .vertices.toSlice()
            result.triangles = .triangles.toSlice()
        }

        return result
    }

    // Returns the counters of the traced scene.
    mtd const stats()->TracedSceneStats
    {
        var result = .counters
        result.staged = cast(u32, .staged.count)
        if .pendingUpload
        {
            result.proxies   = .publishedGeometry.proxies
            result.triangles = .publishedGeometry.triangles
            result.bytes     = .publishedGeometry.bytes
            return result
        }

        result.triangles = .triangles.count - .garbage
        result.bytes     = .blasNodes.count * #sizeof(Gpu.BvhNode) + .vertices.count * #sizeof(TracedVertex) + .triangles.count * #sizeof(TracedTriangle)
        for span in .spans where span.streamed
        {
            result.proxies += 1
        }

        return result
    }
}

private impl RayScene
{
    // Forgets the staged proxy of `primitive`, if any.
    mtd unstage(primitive: u32)
    {
        for proxy, index in .staged where proxy.primitive == primitive
        {
            .stagedTriangles -= proxy.counted
            .staged.removeAtOrdered(index)
            .retire(proxy)
            return
        }
    }

    // Cancels the pending work without joining it on the frame thread.
    mtd dropStaged()
    {
        for proxy in .staged
        {
            .retire(proxy)
        }

        .staged.clear()
        .stagedTriangles = 0
        .reapRetired()
    }

    // Before the mesh loader is cleared, cancel and join workers that still hold its data.
    internal mtd releaseReadyProxySources()
    {
        .dropStaged()
        for proxy in .retired where proxy.sourceLoader and not proxy.sourceReleased.isRaised()
        {
            proxy.work.wait()
        }

        .reapRetired()
    }

    mtd retire(proxy: *StagedProxy)
    {
        if proxy.work.isPending() or proxy == .proxyAppend
        {
            discard proxy.cancelled.raise()
            .retired.add(proxy)
            return
        }

        Memory.delete(proxy)
    }

    mtd reapRetired()
    {
        for index in reversed(.retired.count)
        {
            let proxy = .retired[index]
            if proxy != .proxyAppend and not proxy.work.isPending()
            {
                .retired.removeAt(index)
                Memory.delete(proxy)
            }
        }
    }

    // Inner nodes store child indices. Leaves store triangle indices.
    func rebaseProxyData(nodes: [..] Gpu.BvhNode, triangles: [..] TracedTriangle, firstNode, firstVertex, firstTriangle: u32)
    {
        let inner = nodes.count > 1
        for ref node in nodes
        {
            node.first += (node.count == 0 and inner) ? firstNode : firstTriangle
        }

        for ref triangle in triangles
        {
            triangle.a += firstVertex
            triangle.b += firstVertex
            triangle.c += firstVertex
        }
    }

    // Replaces the old proxy in the batch that publishes the ready hierarchy. Until this
    // batch publishes, the traced tables still refer to the old geometry.
    mtd insert(proxy: *const StagedProxy, copied = false)
    {
        .remove(proxy.primitive)
        let firstVertex   = cast(u32, .vertices.count)
        let firstNode     = cast(u32, .blasNodes.count)
        let firstTriangle = cast(u32, .triangles.count)
        let triangleCount = proxy.triangles.count
        if copied
        {
            .vertices.resizeUninitialized(firstVertex + proxy.vertices.count)
            .blasNodes.resizeUninitialized(firstNode + proxy.nodes.count)
            .triangles.resizeUninitialized(firstTriangle + triangleCount)
        }
        else
        {
            .vertices.add(proxy.vertices.toSlice())
            .blasNodes.add(proxy.nodes.toSlice())
            .triangles.add(proxy.triangles.toSlice())
            rebaseProxyData(.blasNodes.toSlice()[firstNode until], .triangles.toSlice()[firstTriangle until],
                            firstNode, firstVertex, firstTriangle)
        }

        let root = firstNode

        // A proxy emits the radiance of its material evenly: the emissive map of a streamed
        // primitive is not read on the CPU. A clip can light a material that is dark now.
        let primitive = proxy.primitive
        let record    = ref .primitives[primitive]
        record.root          = root
        record.firstTriangle = firstTriangle
        record.triangleCount = cast(u32, triangleCount)
        record.extraOffset   = proxy.extraOffset
        record.publication   = proxyPublicationWords(.revision + 1)
        .emission[primitive].clear()
        if .emits[record.material]
        {
            .emission[primitive].resize(triangleCount)
            for ref share in .emission[primitive]
            {
                deref share = {1, 1, 1}
            }
        }

        .errors[primitive] = proxy.error
        .spans[primitive]  = TracedSpan{firstVertex, cast(u32, proxy.vertices.count), firstNode, cast(u32, .blasNodes.count) - firstNode, true}
        .entered.add(primitive)
    }

    // Makes streamed primitive `primitive` trace nothing; its geometry stays in the arrays until
    // the next compaction.
    mtd remove(primitive: u32)
    {
        // An empty row can still have a published instance when a proxy enters.
        .keepFocusPrimitive(primitive)
        if not .spans[primitive].streamed
        {
            return
        }

        let record = ref .primitives[primitive]
        .garbage    += record.triangleCount
        record.root = .emptyNode
        record.triangleCount = 0
        .emission[primitive].clear()
        .errors[primitive] = 0
        .spans[primitive]  = {}
        .left.add(primitive)
    }

    // Rewrites the arrays after those of the upload with the geometry of the proxies traced now,
    // in the order of their primitives, dropping that of departed ones.
    mtd compact(asyncCopy = false)
    {
        let compaction = Memory.new!{ProxyCompaction}()
        compaction.sourceNodes     = .blasNodes.toSlice()
        compaction.sourceVertices  = .vertices.toSlice()
        compaction.sourceTriangles = .triangles.toSlice()
        compaction.baseNodes       = .baseNodes
        compaction.baseVertices    = .baseVertices
        compaction.baseTriangles   = .baseTriangles

        var liveNodes     = .baseNodes
        var liveVertices  = .baseVertices
        var liveTriangles = .baseTriangles
        for span, primitive in .spans where span.streamed
        {
            let record = ref .primitives[primitive]
            compaction.moves.add({primitive: cast(u32, primitive), source: span, rootOffset: record.root - span.firstNode,
                                  oldTriangle: record.firstTriangle, triangleCount: record.triangleCount,
                                  firstNode: cast(u32, liveNodes), firstVertex: cast(u32, liveVertices),
                                  firstTriangle: cast(u32, liveTriangles)})
            liveNodes     += span.nodeCount
            liveVertices  += span.vertexCount
            liveTriangles += record.triangleCount
        }

        // Reserve once while focus queries and GPU readers still have their old layout.
        // Leave room for appends after the compaction.
        compaction.nodes.reserve(liveNodes + liveNodes / 4)
        compaction.vertices.reserve(liveVertices + liveVertices / 4)
        compaction.triangles.reserve(liveTriangles + liveTriangles / 4)
        let bytes = liveNodes * #sizeof(Gpu.BvhNode) + liveVertices * #sizeof(TracedVertex) + liveTriangles * #sizeof(TracedTriangle)
        if asyncCopy and bytes > ProxyCopyLimit
        {
            .proxyCompaction = compaction
            compaction.work.submit(func|compaction|() { compaction.copy() })
            return
        }

        compaction.copy()
        .publishCompaction(compaction)
        Memory.delete(compaction)
    }

    mtd publishCompaction(compaction: *ProxyCompaction)
    {
        for move in compaction.moves
        {
            .keepFocusPrimitive(move.primitive)
            let record = ref .primitives[move.primitive]
            let span   = ref .spans[move.primitive]
            record.root          = move.firstNode + move.rootOffset
            record.firstTriangle = move.firstTriangle
            span.firstVertex     = move.firstVertex
            span.firstNode       = move.firstNode
        }

        .focusNodes     = #move .blasNodes
        .focusVertices  = #move .vertices
        .focusTriangles = #move .triangles
        .blasNodes      = #move compaction.nodes
        .vertices       = #move compaction.vertices
        .triangles      = #move compaction.triangles
        .garbage        = 0
        .compacted      = true
    }

    // Reports whether the surfaces of `material` belong in the light list. One without any opacity shows no light: it would take
    // shares of the samples from the lights that do.
    func lightsScene(material: Material)->bool
    {
        let isClear = material.baseColor.w <= 0 and (material.alphaMode == .Blend or (material.alphaMode == .Mask and material.alphaCutoff > 0))
        return not material.unlit and
           not material.visibleEmissionOnly and
               not isClear and
           not (material.emissive * material.emissiveStrength).isZero()
    }
}
