#global private

using Core, Core.Math, Gpu.Vulkan

private impl Renderer
{
    mtd recordAdmissionPage(streaming: *MeshStreaming, mesh: *StreamedMesh, number: u32) fail
    {
        try .writeMeshCluster(streaming, mesh, number)
    }

    mtd cancelAdmissionPage(streaming: *MeshStreaming, mesh: *StreamedMesh, number: u32)
    {
        .dropMeshCluster(streaming, ref mesh.clusters, number)
    }
}

#[Swag.CallingConvention(.C)]
func refuseGeometrySubmit(_: VkQueue, _: u32, _: maybe [*] const VkSubmitInfo2, _: VkFence)->VkResult => .VK_ERROR_OUT_OF_HOST_MEMORY

// Classic refinements and cluster pages compete for the same geometry bytes while either upload is in flight.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 28, 0.025)
    let eager = expect Scene.load(path.toString())
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let primitive = ref eager.meshes[0].primitives[0]
    let streams   = GeometryStreams.build(primitive)
    let geometry  = streams.view(primitive.indices.toSlice())
    let head      = geometryHead(primitive, streams)
    let cooked    = MeshPageCook.build(primitive, head, geometry)
    let root      = cooked.groups.back().firstChild
    var writer    = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), 0)
    MeshPageCook.writeDag(ref writer, cooked)
    let packed = writer.finish()
    let index  = expect Streaming.Pack.Index.parse(packed.toSlice())
    let page   = cooked.parts[root].toSlice()
    var bytes: Array!{u8}
    encodeGeometry(ref bytes, head, geometry)
    let level = bytes.toSlice()
    var oldPack: Streaming.MemorySource
    oldPack.add("classic.level", level)

    for pageFirst in [true, false]
    {
        let device = openTestDevice()
        defer closeTestDevice(device)
        var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
        expect renderer.upload(ref scene)
        let streaming = unwrap renderer.meshStreaming
        let mesh      = ref streaming.meshes[0]
        mesh.clusters = readMeshClusters(ref index, cast(u32, primitive.indices.count))
        let cluster  = ref mesh.clusters.clusters[root]
        mesh.levels.resize(2)
        mesh.stage    = .Levels
        mesh.proxy    = 1
        mesh.target   = 0
        mesh.resident = 2
        let base = expect renderer.createGeometry(geometry)
        renderer.publishMeshLevel(mesh, 1, geometry, head, base)

        let classicRequest = streaming.loader.request({source: ref oldPack, resource: "classic.level", size: level.count,
                                                       meshBounds: .Geometry})
        mesh.levels[0].request = classicRequest
        streaming.owners.add(classicRequest.id(), 0)
        cluster.request = streaming.loader.request({decode: func|page|(context: *Streaming.DecodeContext)
        {
            context.output.add(page)
        }})
        streaming.loader.waitFor(classicRequest)
        let loadedBounds = deref (unwrap streaming.loader.meshDrawBounds(classicRequest))
        let expected = geometry.drawBounds()
        Swag.require(loadedBounds.center == expected.center and loadedBounds.extent == expected.extent)
        Swag.require(streaming.loader.data(classicRequest) == level)
        streaming.loader.waitFor(cluster.request)
        let classicBytes = geometry.byteCount()
        let room = pageFirst ? classicBytes + cluster.poolBytes() : Math.max(classicBytes, cluster.poolBytes())
        let resident = renderer.meshResidentBytes()
        let budget   = resident + room
        renderer.setMeshMemoryBudget(budget)
        renderer.setMeshUploadBudget(room)

        var gate = Sync.Event.create()
        var worker: Swag.Work
        Gpu.Diagnostics.submitTransferWork(device, ref worker, func|ref gate|() { gate.wait() })
        defer
        {
            device.setTransferCapture(false)
            gate.signal()
            worker.wait()
            device.drainStreamTransfers()
        }

        let delivery = MeshDelivery{0, 0, classicRequest}
        var spent    = 0_u64
        device.setTransferCapture(true)
        var cancelled: u64
        if pageFirst
        {
            expect renderer.recordAdmissionPage(streaming, mesh, root)
            Swag.require(cluster.uploadSequence != 0 and not cluster.resident)
            device.sealStreamBatch()
            Swag.require(renderer.meshAdmissionBytes() + classicBytes <= budget)
            expect renderer.writeDelivery(streaming, delivery, ref spent, baseOnly: false)
            Swag.require(mesh.uploadSequence == 0, "a classic refinement spent unused bytes inside a committed chunk")

            cancelled = cluster.uploadSequence
            renderer.cancelAdmissionPage(streaming, mesh, root)
            spent = 0
            expect renderer.writeDelivery(streaming, delivery, ref spent, baseOnly: false)
            Swag.require(mesh.uploadSequence == 0, "a cancelled page returned its budget before the transfer finished")
        }
        else
        {
            expect renderer.writeDelivery(streaming, delivery, ref spent, baseOnly: false)
            Swag.require(mesh.uploadSequence != 0 and mesh.resident == 1)
            device.sealStreamBatch()
            expect renderer.recordAdmissionPage(streaming, mesh, root)
            Swag.require(cluster.uploadSequence == 0, "a cluster page spent bytes reserved by an unfinished classic upload")

            cancelled = mesh.uploadSequence
            renderer.setMeshMemoryBudget(resident)
            spent = 0
            expect renderer.writeDelivery(streaming, delivery, ref spent, baseOnly: false)
            Swag.require(mesh.uploadSequence == 0 and mesh.resident == 1)
            renderer.setMeshMemoryBudget(budget)
            expect renderer.recordAdmissionPage(streaming, mesh, root)
            Swag.require(cluster.uploadSequence == 0, "a cancelled refinement returned its budget before the transfer finished")
        }

        Swag.require(not device.streamDone(cancelled) and renderer.meshAdmissionBytes() > resident)
        gate.signal()
        Threading.waitUntil("the cancelled geometry no longer holds a reservation", func|ref renderer, streaming, device, cancelled, resident|()->bool
        {
            expect device.beginStreamingUploads()
            defer device.endStreamingUploads()
            renderer.clusterPages.collectRetired(device)
            renderer.collectRetiredMeshUploads(streaming, device)
            return device.streamDone(cancelled) and renderer.meshCommittedBytes() == resident
        })

        spent = 0
        if pageFirst
        {
            expect renderer.writeDelivery(streaming, delivery, ref spent, baseOnly: false)
            Swag.require(mesh.uploadSequence != 0)
        }
        else
        {
            expect renderer.recordAdmissionPage(streaming, mesh, root)
            Swag.require(cluster.uploadSequence != 0)
        }

        let admitted = renderer.meshAdmissionBytes()
        Swag.require(admitted > resident and admitted <= budget)
        let sequence = device.latestTransferSequence()
        device.sealStreamBatch()
        Threading.waitUntil("the admitted geometry completes its transfer", func|device, sequence|()->bool
        {
            device.collectStreamTransfers()
            return device.streamDone(sequence)
        })

        spent = 0
        if pageFirst
        {
            expect renderer.writeDelivery(streaming, delivery, ref spent, baseOnly: false)
            Swag.require(mesh.resident == 0 and mesh.uploadSequence == 0)
            let uploaded = renderer.meshLevels[renderer.primitives[mesh.primitive].levelFirst].drawBounds
            Swag.require(uploaded.center == loadedBounds.center and uploaded.extent == loadedBounds.extent)
        }
        else
        {
            expect renderer.recordAdmissionPage(streaming, mesh, root)
            Swag.require(cluster.resident and cluster.uploadSequence == 0)
        }

        Swag.require(renderer.meshResidentBytes() == admitted and renderer.meshAdmissionBytes() == admitted)

        if pageFirst
        {
            cluster.request = streaming.loader.request({decode: func|page|(context: *Streaming.DecodeContext)
            {
                context.output.add(page)
            }})
            streaming.loader.waitFor(cluster.request)
            let size = cluster.poolBytes() + cast(u64, ClusterPagePool.SpareWords) * 4
            let gpu: IDevice = device
            let required = (expect gpu.bufferMemory({size: size, usage: .Storage | .Index})).size
            renderer.setMeshMemoryBudget(admitted + required)
            expect renderer.recordAdmissionPage(streaming, mesh, root)
            let failed = cluster.uploadSequence
            Swag.require(failed != 0 and not cluster.resident)

            scope
            {
                let submit = Gpu.Diagnostics.exchangeQueueSubmitEntry(device, ref refuseGeometrySubmit)
                defer discard Gpu.Diagnostics.exchangeQueueSubmitEntry(device, submit)
                device.sealStreamBatch()
                var submitted: Swag.Work
                defer submitted.wait()
                Gpu.Diagnostics.submitTransferWork(device, ref submitted, func||() {})
                Threading.waitUntil("the driver refuses the geometry submission", func|ref submitted|()->bool => submitted.isDone())
                requireError(try renderer.serviceStreaming(), ResultError)
            }

            Swag.require(not device.streamDone(failed) and not cluster.resident)
            Swag.require(renderer.meshResidentBytes() == admitted and renderer.meshAdmissionBytes() > admitted)

            // Replacing the scene drains the failed batch and gives the new scene a fresh budget.
            device.setTransferCapture(false)
            expect renderer.upload(ref scene)
            Swag.require(renderer.meshAdmissionBytes() == renderer.meshResidentBytes())
        }
    }
}

// Whole geometry stays outside the detail share throughout an upload and a
// cancellation. Publication moves the charge to resident storage once.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 48, 0.025)
    let eager = expect Scene.load(path.toString())
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let primitive = ref eager.meshes[0].primitives[0]
    let streams   = GeometryStreams.build(primitive)
    let geometry  = streams.view(primitive.indices.toSlice())
    let head      = geometryHead(primitive, streams)
    var bytes: Array!{u8}
    encodeGeometry(ref bytes, head, geometry)
    let source = bytes.toSlice()
    let loadedBytes = geometry.byteCount()
    Swag.require(loadedBytes > MeshStreaming.MinUploadBytes)

    let device = openTestDevice()
    defer closeTestDevice(device)
    for partial in [true, false]
    {
        var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
        expect renderer.upload(ref scene)
        let streaming = unwrap renderer.meshStreaming
        let mesh      = ref streaming.meshes[0]
        let request   = streaming.loader.request({decode: func|source|(context: *Streaming.DecodeContext)
        {
            context.output.add(source)
        }})
        streaming.loader.waitFor(request)
        mesh.request = request
        streaming.owners.add(request.id(), 0)
        let delivery = MeshDelivery{0, MeshStreaming.Whole, request}
        renderer.setMeshUploadBudget(partial ? 1 : loadedBytes)

        var gate = Sync.Event.create()
        var worker: Swag.Work
        Gpu.Diagnostics.submitTransferWork(device, ref worker, func|ref gate|() { gate.wait() })
        defer
        {
            device.setTransferCapture(false)
            gate.signal()
            worker.wait()
            device.drainStreamTransfers()
        }

        device.setTransferCapture(true)
        var spent = 0_u64
        expect renderer.writeDelivery(streaming, delivery, ref spent, baseOnly: false)
        let sequence = device.latestTransferSequence()
        device.sealStreamBatch()
        Swag.require(sequence != 0 and not device.streamDone(sequence))
        Swag.require(renderer.meshResidentBytes() == 0 and renderer.meshAdmissionBytes() == loadedBytes)
        Swag.require((streaming.transfer.progress != 0) == partial)
        Swag.require(streaming.reservedWholeBytes == (partial ? 0 : loadedBytes))

        var memory = DeviceMemory{heapCount: 1, measured: true}
        memory.heaps[0] = {size: 4 * 1024 * 1024, budget: 4 * 1024 * 1024, usage: loadedBytes, deviceLocal: true}
        renderer.applyDeviceMemory(memory, settle: false)
        let pending = renderer.memoryReport()
        Swag.require(pending.meshFixed == 0 and pending.budgetBase.mesh == loadedBytes)

        if partial
        {
            streaming.forget(request)
            mesh.request = {}
            renderer.collectRetiredMeshUploads(streaming, device)
            renderer.applyDeviceMemory(memory, settle: false)
            Swag.require(renderer.memoryReport().budgetBase.mesh == loadedBytes and streaming.reservedWholeBytes == loadedBytes)
        }

        gate.signal()
        Threading.waitUntil("the whole geometry transfer completes", func|device, sequence|()->bool
        {
            device.collectStreamTransfers()
            return device.streamDone(sequence)
        })

        if partial
        {
            renderer.collectRetiredMeshUploads(streaming, device)
            memory.heaps[0].usage = 0
        }
        else
        {
            spent = 0
            expect renderer.writeDelivery(streaming, delivery, ref spent, baseOnly: false)
        }

        renderer.applyDeviceMemory(memory, settle: false)
        let settled = renderer.memoryReport()
        let fixed = partial ? 0 : loadedBytes
        Swag.require(settled.meshFixed == fixed and settled.budgetBase.mesh == fixed)
        Swag.require(renderer.meshAdmissionBytes() == fixed and streaming.reservedWholeBytes == 0)
    }
}

// A completed cluster plan can be the only pending streaming work. It must start its
// first read, publish the page and let service return to idle without a draw or budget change.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    var files = documentFiles()
    let path = writeWavesDocument(ref files, 28, 0.025)
    let eager = expect Scene.load(path.toString())
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let primitive = ref eager.meshes[0].primitives[0]
    let streams = GeometryStreams.build(primitive)
    let geometry = streams.view(primitive.indices.toSlice())
    let cooked = MeshPageCook.build(primitive, geometryHead(primitive, streams), geometry)
    let root = cooked.groups.back().firstChild
    var writer = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), 0)
    MeshPageCook.writeDag(ref writer, cooked)
    let bytes = writer.finish()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    var source: Streaming.MemorySource
    source.add("waves.pack", bytes.toSlice())

    let device = openTestDevice()
    defer closeTestDevice(device)
    var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    let idle = func|renderer = ref renderer|()->bool => not (expect renderer.serviceStreaming())
    Threading.waitUntil("the renderer is idle before a cluster plan", idle)

    let meshes = unwrap renderer.meshStreaming
    meshes.untimed = true
    let planner = ref meshes.planner!.clusters
    let mesh = ref meshes.meshes[0]
    mesh.clusters = readMeshClusters(ref index, cast(u32, primitive.indices.count))
    mesh.stage    = .Levels
    mesh.priority = 1
    let pack = Memory.new!{Streaming.Pack.Source}()
    mesh.pack = pack
    pack.open(index, "waves.pack", ref source)
    meshes.hasClusters = true
    meshes.clusterRevision += 1
    meshes.wantCluster(0, root, 1)
    let page = ref mesh.clusters.clusters[root]
    let gpu: IDevice = device
    let size = page.poolBytes() + cast(u64, ClusterPagePool.SpareWords) * 4
    meshes.clusterBudget = (expect gpu.bufferMemory({size: size, usage: .Storage | .Index})).size

    var spent = 0_u64
    expect renderer.pumpClusterPlan(meshes, planner, unwrap renderer.streamScheduler, meshes.clusterBudget, ref spent)
    planner.work.wait()
    Swag.require(planner.running and planner.kept == 1 and meshes.loader.isIdle())
    Swag.require(expect renderer.serviceStreaming(), "a completed cluster admission plan was ignored")
    Threading.waitUntil("the cluster page is published and streaming returns to idle", idle)
    Swag.require(page.resident and meshes.loadedRegions == 1 and renderer.isStreamingSettled())

    // Collect a trim result but reopen admission before the device can apply it.
    let scheduler = unwrap renderer.streamScheduler
    let restored = meshes.clusterBudget
    planner.work.wait()
    planner.running = false
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, 0, ref spent)
    planner.work.wait()
    Swag.require(planner.kept == 0 and planner.drop < planner.order.count)
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, restored, ref spent)
    Swag.require(page.resident and meshes.releasedRegions == 0, "an abandoned trim retired a visible page")
    planner.work.wait()

    // The global budget can change while the cluster allowance remains constant.
    let previous = renderer.meshMemoryBudget
    renderer.setMeshMemoryBudget(renderer.meshAdmissionBytes() - page.place.bytes)
    planner.running = false
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, restored, ref spent)
    planner.work.wait()
    Swag.require(planner.drop < planner.order.count)
    renderer.setMeshMemoryBudget(previous)
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, restored, ref spent)
    Swag.require(page.resident and meshes.releasedRegions == 0, "a plan built under the previous cap retired a visible page")

    // Releasing an unrelated geometry charge can make room without a budget edit.
    planner.work.wait()
    renderer.setMeshMemoryBudget(renderer.meshAdmissionBytes())
    let other = page.place.bytes
    renderer.eagerMeshBytes += other
    planner.running = false
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, restored, ref spent)
    planner.work.wait()
    Swag.require(planner.drop < planner.order.count)
    renderer.eagerMeshBytes -= other
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, restored, ref spent)
    Swag.require(page.resident and meshes.releasedRegions == 0, "retired geometry left enough room for the visible page")
    renderer.setMeshMemoryBudget(previous)

    func queuePage(renderer: *Renderer, meshes: *MeshStreaming, planner: *ClusterPlanner, scheduler: *StreamingScheduler,
                   page: *MeshCluster, room: u64)->u64
    {
        planner.work.wait()
        planner.running = false
        var spent = 0_u64
        expect renderer.pumpClusterPlan(meshes, planner, scheduler, room, ref spent)
        planner.work.wait()
        expect renderer.pumpClusterPlan(meshes, planner, scheduler, room, ref spent)
        Swag.require(page.request.isValid())
        meshes.loader.waitFor(page.request)
        planner.work.wait()
        expect renderer.pumpClusterPlan(meshes, planner, scheduler, room, ref spent)
        planner.work.wait()
        Swag.require(page.uploadSequence != 0 and not page.resident and planner.kept == 1)
        return page.uploadSequence
    }

    // A transfer accepted under a permissive plan can finish just before trim starts.
    // Keep its ownership until the trim plan retires it, without publishing its contents.
    planner.work.wait()
    renderer.dropMeshCluster(meshes, ref mesh.clusters, root)
    device.setTransferCapture(true)
    defer device.setTransferCapture(false)
    let sequence = queuePage(ref renderer, meshes, planner, scheduler, page, restored)
    let reserved = meshes.reservedBytes
    device.sealStreamBatch()
    Threading.waitUntil("the queued page transfer completes", func|device, sequence|()->bool
    {
        device.collectStreamTransfers()
        return device.streamDone(sequence)
    })

    expect renderer.pumpClusterPlan(meshes, planner, scheduler, 0, ref spent)
    Swag.require(not page.resident and page.uploadSequence == sequence and meshes.reservedBytes == reserved)
    planner.work.wait()
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, 0, ref spent)
    Swag.require(not page.resident and page.uploadSequence == 0 and meshes.retiredUploads.count == 1)
    Swag.require(meshes.reservedBytes == reserved)
    renderer.collectRetiredMeshUploads(meshes, device)
    Swag.require(meshes.retiredUploads.isEmpty() and meshes.reservedBytes == 0)

    // Also leave a worker holding the transfer when the trim plan retires the page.
    var gate = Sync.Event.create()
    var worker: Swag.Work
    Gpu.Diagnostics.submitTransferWork(device, ref worker, func|ref gate|() { gate.wait() })
    defer
    {
        gate.signal()
        worker.wait()
        device.drainStreamTransfers()
    }

    let pending = queuePage(ref renderer, meshes, planner, scheduler, page, restored)
    device.sealStreamBatch()
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, 0, ref spent)
    planner.work.wait()
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, 0, ref spent)
    renderer.collectRetiredMeshUploads(meshes, device)
    Swag.require(not device.streamDone(pending) and not page.resident and meshes.reservedBytes == reserved)
    gate.signal()
    Threading.waitUntil("the retired cluster transfer returns its reservation", func|renderer = ref renderer, device, meshes, pending|()->bool
    {
        device.collectStreamTransfers()
        renderer.collectRetiredMeshUploads(meshes, device)
        return device.streamDone(pending) and meshes.retiredUploads.isEmpty() and meshes.reservedBytes == 0
    })
    Swag.require(meshes.loadedRegions == 1 and not page.resident)
    Console.printf("cluster trim: stale plans preserve the visible page, trimmed transfers return % bytes after completion\n", reserved)
}

// Dense capture yields between ranges and finishes a consistent cut across frame rollover.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    const Pages = cast(u32, ClusterPlanner.CapturePages * 2 + 5)
    const Room = 8192_u64
    let device = openTestDevice()
    defer closeTestDevice(device)
    var renderer = expect Renderer.create(device, {quality: .Reference})
    let scheduler = unwrap renderer.streamingScheduler()
    let meshes = MeshStreaming.create(null, false, scheduler)
    renderer.meshStreaming = meshes
    meshes.untimed = true
    meshes.hasClusters = true
    meshes.meshes.resize(1)
    let mesh = ref meshes.meshes[0]
    mesh.stage = .Levels
    mesh.priority = 1
    mesh.pack = Memory.new!{Streaming.Pack.Source}()
    mesh.clusters.clusters.resize(Pages)
    for ref page, index in mesh.clusters.clusters
    {
        page.bytes = Room
        meshes.wantCluster(0, cast(u32, index), 1)
    }

    let page = ref mesh.clusters.clusters[0]
    page.request = meshes.loader.request({decode: func(_: *Streaming.DecodeContext) {}})
    meshes.trackCluster({0, 0}, page)
    let planner = ref meshes.planner!.clusters
    planner.entries.reserve(Pages)

    var spent = 0_u64
    let expired = StreamingFrameBudget.start(true, 33)
    Threading.Thread.sleep(5_ms)
    Swag.require(not expired.hasRoom())
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, Room, ref spent, expired)
    Swag.require(planner.entries.isEmpty())
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, Room, ref spent)
    Swag.require(planner.entries.count == ClusterPlanner.CapturePages and planner.pending(meshes.clusterRevision))

    // Late feedback changes the old cut before it is frozen. A new frame then asks
    // for a different page. Neither change may produce a mixture of the two cuts.
    meshes.wantCluster(0, Pages - 1, 4)
    meshes.resetClusterDemand()
    meshes.wantCluster(0, 0, 9)
    meshes.clusterFeedbackPending = true
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, Room, ref spent)
    Swag.require(planner.entries.count == ClusterPlanner.CapturePages and planner.entries[0].needsDrop)

    renderer.dropMeshCluster(meshes, ref mesh.clusters, 0)
    while planner.captureCount
    {
        expect renderer.pumpClusterPlan(meshes, planner, scheduler, Room, ref spent)
    }

    planner.work.wait()
    Swag.require(planner.entries.count == Pages and planner.kept == 1)
    Swag.require((planner.order[0] & 0xFFFF_FFFF) == Pages - 1 and not planner.entries[0].needsDrop)
    Swag.require(meshes.clusterFeedbackPending and spent == 0)

    // Switch to trim before applying the old result. The next capture uses the new frame.
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, 0, ref spent)
    planner.work.wait()
    Swag.require(planner.entries.count == 1 and planner.entries[0].rank == ~orderedBits(9_f32))
    Swag.require(planner.kept == 0 and not meshes.clusterFeedbackPending)

    // The same settled cut can be observed through more than one view.
    let serial = planner.captureSerial
    meshes.resetClusterDemand()
    meshes.wantCluster(0, 0, 8)
    meshes.wantCluster(0, 0, 9)
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, 0, ref spent)
    Swag.require(planner.captureSerial == serial and not planner.pending(meshes.clusterRevision))

    meshes.resetClusterDemand()
    meshes.wantCluster(0, 0, 10)
    expect renderer.pumpClusterPlan(meshes, planner, scheduler, 0, ref spent)
    planner.work.wait()
    Swag.require(planner.captureSerial > serial and planner.entries[0].rank == ~orderedBits(10_f32))
}

// The small root becomes drawable while the larger root waits for enough pages.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    var files = documentFiles()
    let path = writeWavesDocument(ref files, 28, 0.025)
    let eager = expect Scene.load(path.toString())
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let second = scene.meshes[0].primitives[0]
    scene.meshes[0].primitives.add(second)
    let primitive = ref eager.meshes[0].primitives[0]
    let streams = GeometryStreams.build(primitive)
    let geometry = streams.view(primitive.indices.toSlice())
    let cooked = MeshPageCook.build(primitive, geometryHead(primitive, streams), geometry)
    var writer = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), 7)
    MeshPageCook.writeDag(ref writer, cooked)
    let bytes = writer.finish()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    let template = readMeshClusters(ref index, cast(u32, primitive.indices.count))
    let sourceRoot = template.groups[template.root()]
    var page = template.clusters[sourceRoot.firstChild]
    page.source = MeshPageCook.NoGroup
    page.group = 0

    var source: Streaming.MemorySource
    source.add("roots.pack", bytes.toSlice())
    let device = openTestDevice()
    defer closeTestDevice(device)
    var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    renderer.setMeshStreamingActive(0, true)
    let idle = func|renderer = ref renderer|()->bool => not (expect renderer.serviceStreaming())
    Threading.waitUntil("the classic fallback is ready before admitting roots", idle)
    Swag.require(renderer.primitives[0].indexCount and renderer.primitives[1].indexCount)
    let scheduler = unwrap renderer.streamScheduler
    let meshes = unwrap renderer.meshStreaming
    Swag.require(meshes.meshes.count == 2)
    let planner = ref meshes.planner!.clusters
    meshes.hasClusters = true
    meshes.untimed = true
    meshes.clusterRevision += 1
    let cost = page.poolBytes()
    for ref mesh, number in meshes.meshes
    {
        let children = number == 0 ? 2_u32 : 1_u32
        var root = sourceRoot
        root.firstChild = 0
        root.childCount = children
        root.firstParent = 0
        root.parentCount = 0
        root.bytes = children * page.bytes
        root.poolBytes = children * cost
        mesh.clusters.groups.add(root)
        mesh.stage = .Levels
        mesh.priority = 1
        let pack = Memory.new!{Streaming.Pack.Source}()
        pack.open(index, "roots.pack", ref source)
        mesh.pack = pack
        for child in children
        {
            mesh.clusters.clusters.add(page)
            meshes.wantCluster(cast(u32, number), child, number == 0 ? 2 : 1)
        }
    }

    let base = renderer.meshAdmissionBytes()
    func chunkBytes(gpu: IDevice, payload: u64)->u64
    {
        let size = payload + cast(u64, ClusterPagePool.SpareWords) * 4
        return (expect gpu.bufferMemory({size: size, usage: .Storage | .Index})).size
    }
    let smallCommit = chunkBytes(device, cost)
    let bothCommit  = smallCommit + chunkBytes(device, 2 * cost)
    renderer.setMeshMemoryBudget(base + smallCommit)
    func pump(renderer: *Renderer, meshes: *MeshStreaming, planner: *ClusterPlanner, scheduler: *StreamingScheduler, room: u64)
    {
        let device = expect cast(*VulkanDevice, renderer.device)
        expect device.beginStreamingUploads()
        defer device.endStreamingUploads()
        renderer.clusterPages.collectRetired(device)
        renderer.collectRetiredMeshUploads(meshes, device)
        planner.work.wait()
        var spent = 0_u64
        expect renderer.pumpClusterPlan(meshes, planner, scheduler, room, ref spent)
    }

    Threading.waitUntil("the small root becomes resident under the tight allowance",
                        func|renderer = ref renderer, meshes, planner, scheduler, cost|()->bool
    {
        pump(renderer, meshes, planner, scheduler, cost)
        return meshes.residentRegions == 1
    })

    let large = ref meshes.meshes[0].clusters
    let small = ref meshes.meshes[1].clusters.clusters[0]
    Swag.require(small.resident and not large.clusters[0].holdsResources() and not large.clusters[1].holdsResources())
    Swag.require(renderer.meshAdmissionBytes() <= base + cost)
    let memory = renderer.memoryReport()
    Swag.require(memory.clusterPayload == cost and memory.clusterCommitted >= cost)
    Console.printf("cluster root pool: % committed bytes under a % byte allowance\n", memory.clusterCommitted, smallCommit)
    Swag.require(memory.clusterCommitted <= smallCommit)
    renderer.poolClusterPages = true
    if expect renderer.refreshClusterResidency()
    {
        Swag.require(renderer.clusterTables.isResident(1, 0) and not renderer.clusterTables.isResident(0, 0))
    }

    renderer.setMeshMemoryBudget(base + bothCommit)
    Threading.waitUntil("the larger root becomes resident when the allowance grows",
                        func|renderer = ref renderer, meshes, planner, scheduler, cost|()->bool
    {
        pump(renderer, meshes, planner, scheduler, 3 * cost)
        return meshes.residentRegions == 3
    })

    Swag.require(renderer.meshAdmissionBytes() <= base + 3 * cost)
    Swag.require(renderer.memoryReport().clusterCommitted <= bothCommit)
    if expect renderer.refreshClusterResidency()
    {
        Swag.require(renderer.clusterTables.isResident(0, 0) and renderer.clusterTables.isResident(1, 0))
    }

    renderer.setMeshMemoryBudget(base + smallCommit)
    Threading.waitUntil("trim again leaves the smaller complete root",
                        func|renderer = ref renderer, meshes, planner, scheduler, cost, smallCommit|()->bool
    {
        pump(renderer, meshes, planner, scheduler, cost)
        return meshes.residentRegions == 1 and renderer.memoryReport().clusterCommitted <= smallCommit
    })

    Swag.require(small.resident and not large.clusters[0].holdsResources() and not large.clusters[1].holdsResources())
    Swag.require(renderer.meshAdmissionBytes() <= base + cost)
    Swag.require(renderer.memoryReport().clusterCommitted <= smallCommit)
    if expect renderer.refreshClusterResidency()
    {
        Swag.require(renderer.clusterTables.isResident(1, 0) and not renderer.clusterTables.isResident(0, 0))
    }

    Console.printf("cluster roots: % bytes admits the smaller root; % bytes admits both roots; trimming restores the smaller root\n", cost, 3 * cost)

    // Start both roots in a full-size chunk, then lower the budget below that allocation.
    renderer.dropMeshCluster(meshes, ref meshes.meshes[1].clusters, 0)
    let fullCommit = chunkBytes(device, cast(u64, ClusterPagePool.ChunkWords) * 4)
    renderer.setMeshMemoryBudget(base + fullCommit)
    Threading.waitUntil("both roots fill part of a shared full-size chunk",
                        func|renderer = ref renderer, meshes, planner, scheduler, cost|()->bool
    {
        pump(renderer, meshes, planner, scheduler, 3 * cost)
        return meshes.residentRegions == 3
    })
    Swag.require(renderer.memoryReport().clusterCommitted == fullCommit)
    Swag.require(small.place.chunk == large.clusters[0].place.chunk)
    // A submitted reader keeps the old range even while the next plan replaces its chunk.
    let gpu: IDevice = device
    const HeaderBytes = #sizeof(ClusterPageHead)
    let previous = renderer.clusterPages.chunks[small.place.chunk].words
    let readback = expect gpu.createBuffer({size: HeaderBytes, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    var oldRead: CommandList
    oldRead.barrier(Barrier.ofBuffer(previous, .AnyRead, .CopySource))
    oldRead.copyBuffer(previous, cast(u64, small.place.words.first) * 4, readback, 0, HeaderBytes)
    let lastReader = expect submitList(gpu, ref oldRead)
    renderer.setMeshMemoryBudget(base + smallCommit)
    Threading.waitUntil("the smaller drawable root survives the reduced chunk allowance",
                        func|renderer = ref renderer, meshes, planner, scheduler, small, cost|()->bool
    {
        pump(renderer, meshes, planner, scheduler, cost)
        Swag.require(renderer.primitives[0].indexCount and renderer.primitives[1].indexCount)
        return meshes.residentRegions == 1 and small.resident
    })
    expect gpu.wait(lastReader)
    expect gpu.invalidateBuffer(readback, 0, HeaderBytes)
    let encoded = cooked.parts[sourceRoot.firstChild].toSlice()
    let widened = ClusterPage.widened(encoded)
    let header = widened.isEmpty() ? encoded : widened.toSlice()
    Swag.require((expect gpu.mapBuffer(readback)) == header[until HeaderBytes])
    let trimmed = renderer.memoryReport()
    Console.printf("cluster pool shrink: % to % committed bytes for % payload bytes\n", fullCommit, trimmed.clusterCommitted, trimmed.clusterPayload)
    Swag.require(trimmed.clusterPayload == cost and trimmed.clusterCommitted <= smallCommit)
    if expect renderer.refreshClusterResidency()
    {
        Swag.require(renderer.clusterTables.isResident(1, 0) and not renderer.clusterTables.isResident(0, 0))
    }
}

// Cancelling the second partial upload keeps both reservations charged until their transfers finish.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 2, 4)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let eager    = expect Scene.load(path.toString())
    let sphere   = ref eager.meshes[0].primitives[0]
    let streams  = GeometryStreams.build(sphere)
    let geometry = streams.view(sphere.indices.toSlice())
    var encoded: Array!{u8}
    encodeGeometry(ref encoded, geometryHead(sphere, streams), geometry)
    let bytes = encoded.toSlice()
    let size  = geometry.byteCount()
    Swag.require(size > MeshStreaming.MinUploadBytes)

    let device = openTestDevice()
    defer closeTestDevice(device)
    var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    renderer.setMeshUploadBudget(1)
    let streaming = unwrap renderer.meshStreaming
    var gate = Sync.Event.create()
    var worker: Swag.Work
    Gpu.Diagnostics.submitTransferWork(device, ref worker, func|ref gate|() { gate.wait() })
    defer
    {
        device.setTransferCapture(false)
        gate.signal()
        worker.wait()
        device.drainStreamTransfers()
    }

    device.setTransferCapture(true)
    var requests: [2] Streaming.Request
    for index in 2_u32
    {
        let mesh = ref streaming.meshes[index]
        let request = streaming.loader.request({decode: func|bytes|(context: *Streaming.DecodeContext) { context.output.add(bytes) }})
        requests[index] = request
        mesh.request = request
        streaming.owners.add(request.id(), index)
        streaming.loader.waitFor(request)
        var spent = 0_u64
        expect renderer.writeDelivery(streaming, {index, MeshStreaming.Whole, request}, ref spent, baseOnly: true, urgent: true)
        device.sealStreamBatch()
        Swag.require(spent == MeshStreaming.MinUploadBytes and renderer.primitives[index].indexCount == 0)
    }

    let sequence = device.latestTransferSequence()
    Swag.require(not device.streamDone(sequence) and renderer.meshAdmissionBytes() == size * 2)
    Swag.require(streaming.transfer.request == requests[0] and streaming.baseTransfer.request == requests[1])
    renderer.applyDeviceMemory({}, settle: false)
    Swag.require(renderer.memoryReport().budgetBase.mesh == size * 2)

    for index in reversed(2_u32)
    {
        streaming.forget(requests[index])
        streaming.meshes[index].request = {}
    }

    renderer.collectRetiredMeshUploads(streaming, device)
    Swag.require(streaming.retiredUploads.count == 2 and streaming.reservedWholeBytes == size * 2)
    Swag.require(renderer.meshAdmissionBytes() == size * 2 and not streaming.baseTransfer.request.isValid())
    gate.signal()
    Threading.waitUntil("the two partial uploads release their reservations", func|renderer = ref renderer, device, streaming, sequence|()->bool
    {
        device.collectStreamTransfers()
        renderer.collectRetiredMeshUploads(streaming, device)
        return device.streamDone(sequence) and streaming.retiredUploads.isEmpty()
    })
    renderer.applyDeviceMemory({}, settle: false)
    Swag.require(not streaming.reservedWholeBytes and not renderer.meshAdmissionBytes())
    Swag.require(renderer.memoryReport().budgetBase.mesh == 0)
}

// A newly ready visible base must enter the admission window while a large batch of
// previously decoded, off-screen meshes is still waiting for its turn.
func checkLateVisibleBase(preparedBatches: u32)
{
    const OldMeshes = 4096_u32
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, OldMeshes + 1, 0)
    let eager = expect Scene.load(path.toString())
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let primitive = ref eager.meshes[0].primitives[0]
    let streams   = GeometryStreams.build(primitive)
    let geometry  = streams.view(primitive.indices.toSlice())
    var encoded: Array!{u8}
    encodeGeometry(ref encoded, geometryHead(primitive, streams), geometry)
    var source: Streaming.MemorySource
    source.add("geometry", encoded.toSlice())

    let device = openTestDevice()
    defer closeTestDevice(device)
    var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    let streaming = unwrap renderer.meshStreaming
    streaming.untimed = true
    let size = encoded.count
    var last: Streaming.Request
    streaming.loader.batch(func|streaming, source = ref source, size, ref last|()
    {
        for index in OldMeshes
        {
            let mesh = ref streaming.meshes[index]
            let load = streaming.loader.request({source, resource: "geometry", size, key: 1})
            streaming.active.add(index)
            streaming.owners.add(load.id(), index)
            mesh.request = load
            mesh.stage   = .Whole
            last = load
        }
    })
    streaming.loader.waitFor(last)
    let expired = StreamingFrameBudget.start(true, 33)
    Threading.Thread.sleep(5_ms)
    Swag.require(not expired.hasRoom())
    for _ in preparedBatches
    {
        expect renderer.pumpStreaming(null, streaming, capped: true, budget: expired)
    }

    Swag.require(streaming.delivered.count == 64, "one preparation pass must take a bounded batch of notifications")
    Swag.require(streaming.ready.count == preparedBatches * 64 and renderer.meshResidentBytes() == 0)

    let visible = ref streaming.meshes[OldMeshes]
    let load = streaming.loader.request({source: ref source, resource: "geometry", size, priority: 1000})
    streaming.active.add(OldMeshes)
    streaming.owners.add(load.id(), OldMeshes)
    visible.request  = load
    visible.stage    = .Whole
    visible.seen     = true
    visible.coverage = 1
    streaming.loader.waitFor(load)

    var passes = 0_u32
    while not visible.whole and passes <= OldMeshes / 64
    {
        expect renderer.pumpStreaming(null, streaming, capped: true, budget: expired)
        passes += 1
    }

    Swag.require(visible.whole and passes == 1,
                 Format.toString("a visible base waited % passes behind % earlier uploads", passes, OldMeshes))
    Swag.require(renderer.primitives[OldMeshes].indexCount == primitive.indices.count)
    Swag.require(renderer.meshResidentBytes() == geometry.byteCount())

    renderer.setMeshUploadBudget(geometry.byteCount())
    expect renderer.pumpStreaming(null, streaming, capped: true)
    Swag.require(renderer.meshResidentBytes() == geometry.byteCount() * 2, "the next pass must also admit earlier work")
    Console.printf("visible mesh: % pass with % completed tickets, % previously prepared\n",
                   passes, OldMeshes, preparedBatches * 64)
}

// A late visible base overtakes thousands of notifications still in the loader.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    checkLateVisibleBase(1)
}

// The same guarantee applies when the earlier notifications are all ready for upload.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    checkLateVisibleBase(64)
}

// A GPU budget denial releases the staging of a large base, then freeing the device
// allocation wakes its source load without rendering a frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const MiB    = 1024 * 1024_u64
    const Budget = 32 * MiB
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 2, 6)
    let asset = expect Scene.load(path.toString())
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let largePrimitive = ref asset.meshes[0].primitives[0]
    let largeStreams   = GeometryStreams.build(largePrimitive)
    let large          = largeStreams.view(largePrimitive.indices.toSlice())
    Swag.require(large.streams()[0].count > MiB)

    let sphere = icosphere(0)
    var smallPrimitive = Primitive{positions: sphere.positions, normals: sphere.positions, indices: sphere.indices}
    let smallStreams = GeometryStreams.build(ref smallPrimitive)
    let small        = smallStreams.view(smallPrimitive.indices.toSlice())
    var encoded: Array!{u8}
    encodeGeometry(ref encoded, geometryHead(ref smallPrimitive, smallStreams), small)
    var source: Streaming.MemorySource
    source.add("small", encoded.toSlice())

    let device = openTestDevice({validation: true, memoryBudget: Budget})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.setMeshUploadBudget(large.byteCount())
    expect renderer.upload(ref scene)
    let streaming = unwrap renderer.meshStreaming
    streaming.untimed = true
    Swag.require(streaming.loader.isIdle())
    streaming.loader.stop()
    let stagingBudget = encoded.count * 2
    streaming.loader = Streaming.Loader.create({stagingBudget: stagingBudget, submitOnWorker: true}, "Test Mesh Loader", decodeWorkers: 2)
    streaming.active.add(0)
    let blocked = ref streaming.meshes[0]
    blocked.seen     = true
    blocked.coverage = 1
    streaming.loadWhole(0, false)
    let original = blocked.request
    streaming.loader.waitFor(original)
    let held = streaming.loader.stats().stagingBytes
    Swag.require(held > stagingBudget)

    let free = device.availableMemory()
    Swag.require(free > 4 * MiB)
    let filler = expect gpu.createBuffer({size: free - MiB, usage: .Storage}, [])
    let denials = device.stats().budgetDenials

    let fitting = ref streaming.meshes[1]
    let next = streaming.loader.request({source: ref source, resource: "small", size: encoded.count})
    streaming.active.add(1)
    streaming.owners.add(next.id(), 1)
    fitting.request  = next
    fitting.stage    = .Whole
    fitting.seen     = true
    fitting.coverage = 0.1
    Swag.require(streaming.loader.state(next) == .Queued)

    Threading.waitUntil("the GPU budget refuses the large mesh", func|renderer = ref renderer, device, denials|()->bool
    {
        discard expect renderer.serviceStreaming()
        return device.stats().budgetDenials > denials
    })
    Swag.require(streaming.loader.state(original) == .Released, "the refused mesh must yield its staging lease")

    Threading.waitUntil("the smaller mesh streams behind the refused base", func|renderer = ref renderer, streaming, fitting, stagingBudget|()->bool
    {
        discard expect renderer.serviceStreaming()
        return fitting.whole and streaming.loader.stats().stagingBytes <= stagingBudget
    })
    Swag.require(not blocked.whole)
    Console.printf("refused mesh: yielded % staging bytes, then published the smaller base under the same device limit\n", held)

    gpu.destroyBuffer(filler)
    Threading.waitUntil("retiring the buffer makes room for the original mesh", func|renderer = ref renderer, streaming, blocked|()->bool
    {
        discard expect renderer.serviceStreaming()
        return blocked.whole and streaming.loader.stats().stagingBytes == 0
    })

    Swag.require(renderer.primitives[0].indexCount == largePrimitive.indices.count)
    Swag.require(renderer.primitives[1].indexCount == smallPrimitive.indices.count)
    Swag.require(device.stats().peakAllocatedBytes <= Budget)
}

// The decoded geometry and one short copy fit the device even when the ordinary slice does not.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const MiB = 1024 * 1024_u64
    const Budget = 48 * MiB
    const Slice = 2 * MiB
    const Headroom = 512 * 1024_u64
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 2, 0)
    let asset = expect Scene.load(path.toString())
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let smallPrimitive = ref asset.meshes[0].primitives[0]
    let smallStreams = GeometryStreams.build(smallPrimitive)
    let small = smallStreams.view(smallPrimitive.indices.toSlice())

    let sphere = icosphere(7)
    var largePrimitive = Primitive{positions: sphere.positions, normals: sphere.positions, indices: sphere.indices}
    let largeStreams = GeometryStreams.build(ref largePrimitive)
    let large = largeStreams.view(largePrimitive.indices.toSlice())
    Swag.require(large.streams()[0].count > Slice and large.streams()[2].count > Slice)
    var largeBytes, smallBytes: Array!{u8}
    encodeGeometry(ref largeBytes, geometryHead(ref largePrimitive, largeStreams), large)
    encodeGeometry(ref smallBytes, geometryHead(smallPrimitive, smallStreams), small)
    var source: Streaming.MemorySource
    source.add("large", largeBytes.toSlice())
    source.add("small", smallBytes.toSlice())

    let device = openTestDevice({validation: true, memoryBudget: Budget})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.setMeshUploadBudget(Slice)
    expect renderer.upload(ref scene)
    let streaming = unwrap renderer.meshStreaming
    streaming.untimed = true

    let available = device.availableMemory()
    Swag.require(available > large.byteCount() + Headroom + 4 * MiB)
    var filler = expect gpu.createBuffer({size: available - large.byteCount() - Headroom, usage: .Storage}, [])
    defer gpu.destroyBuffer(filler)
    let denials = device.stats().budgetDenials

    let background = ref streaming.meshes[0]
    let first = streaming.loader.request({source: ref source, resource: "large", size: largeBytes.count, priority: 1, meshBounds: .Geometry})
    streaming.active.add(0)
    streaming.owners.add(first.id(), 0)
    background.request  = first
    background.stage    = .Whole
    background.seen     = true
    background.coverage = 0.1
    streaming.loader.waitFor(first)

    Threading.waitUntil("the capped upload attempts the first slice", func|renderer = ref renderer, device, denials, streaming|()->bool
    {
        discard expect renderer.serviceStreaming()
        return streaming.transfer.progress > 0 or device.stats().budgetDenials > denials
    })
    let progress = streaming.transfer.progress
    Console.printf("incremental base: % of % bytes copied with % bytes left for staging\n",
                   progress, large.byteCount(), Headroom)
    Swag.require(progress > 0 and progress <= Headroom and not background.whole,
                 "the first staging slice must fit beside the destination")

    let foreground = ref streaming.meshes[1]
    let second = streaming.loader.request({source: ref source, resource: "small", size: smallBytes.count, priority: 2, meshBounds: .Geometry})
    streaming.active.add(1)
    streaming.owners.add(second.id(), 1)
    foreground.request  = second
    foreground.stage    = .Whole
    foreground.seen     = true
    foreground.coverage = 1

    Threading.waitUntil("the smaller base publishes while the large mesh is still partial", func|renderer = ref renderer, background, foreground|()->bool
    {
        discard expect renderer.serviceStreaming()
        Swag.require(not background.whole)
        return foreground.whole
    })

    Threading.waitUntil("the large destination finishes under the same memory cap", func|renderer = ref renderer, background|()->bool
    {
        discard expect renderer.serviceStreaming()
        return background.whole
    })
    let bounds = renderer.primitives[0].drawBounds
    let expected = large.drawBounds()
    Swag.require(bounds.center == expected.center and bounds.extent == expected.extent)
    Swag.require(renderer.primitives[0].indexCount == largePrimitive.indices.count)
    Swag.require(renderer.primitives[1].indexCount == smallPrimitive.indices.count)
    gpu.destroyBuffer(filler)
    filler = {}
    var retire: CommandList
    expect gpu.wait(expect submitList(gpu, ref retire))

    let vertices = large.streams()[0]
    let indices  = large.streams()[2]
    let readback = expect gpu.createBuffer({size: large.byteCount(), usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    let primitive = ref renderer.primitives[0]
    var read: CommandList
    read.barriers([Barrier.ofBuffer(primitive.vertices, .AnyRead, .CopySource),
                   Barrier.ofBuffer(primitive.indices, .AnyRead, .CopySource)])
    read.copyBuffer(primitive.vertices, 0, readback, 0, vertices.count)
    read.copyBuffer(primitive.indices, 0, readback, vertices.count, indices.count)
    expect gpu.wait(expect submitList(gpu, ref read))
    expect gpu.invalidateBuffer(readback, 0, large.byteCount())
    let copied = expect gpu.mapBuffer(readback)
    Swag.require(copied[0 until vertices.count] == vertices and copied[vertices.count to] == indices)
    Swag.require(device.stats().peakAllocatedBytes <= Budget)
}

// The page dependencies of a dense classic cut must be requested off the device thread.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Pages = 8192_u32
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 2, 0)
    let asset = expect Scene.load(path.toString())
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let primitive = ref asset.meshes[0].primitives[0]
    let streams   = GeometryStreams.build(primitive)
    let geometry  = streams.view(primitive.indices.toSlice())
    let head      = geometryHead(primitive, streams)
    let authored  = MeshPageCook.build(primitive, head, geometry)
    Swag.require(authored.parts.count == 1)
    let page = authored.parts[0].toSlice()

    var writer = Streaming.Pack.Writer.create(1, 1)
    for index in Pages
    {
        writer.add(1, Format.toString("page-%", index), [page])
    }
    let bytes = writer.finish()
    var source: Streaming.MemorySource
    source.add("cut", bytes.toSlice())
    let pack = Memory.new!{Streaming.Pack.Source}()
    pack.open(expect Streaming.Pack.Index.parse(bytes.toSlice()), "cut", ref source)

    let device = openTestDevice()
    defer closeTestDevice(device)
    var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.setMeshLevelError(0)
    expect renderer.upload(ref scene)
    let streaming = unwrap renderer.meshStreaming
    streaming.untimed = true
    let mesh = ref streaming.meshes[0]
    streaming.active.add(0)
    mesh.stage = .Levels
    mesh.pack = pack
    mesh.cuts = true
    mesh.levels.resize(2)
    mesh.levels[0].bytes = cast(u64, Pages) * geometry.indices.count * #sizeof(u32) + geometry.byteCount()
    mesh.levels[1].error = 1
    mesh.levels[1].bytes = geometry.byteCount()
    mesh.resident = 2
    mesh.proxy = 1
    mesh.target = 0
    mesh.seen = true
    mesh.scale = 4096
    mesh.coverage = 1
    renderer.publishMeshLevel(mesh, 1, geometry, head, expect renderer.createGeometry(geometry))

    mesh.clusters.groups.add({error: 1, childCount: Pages})
    for index in Pages
    {
        let resource = pack.packIndex().find(Format.toString("page-%", index))
        Swag.require(resource != Streaming.Pack.NoResource)
        mesh.clusters.clusters.add({source: MeshPageCook.NoGroup, resource, bytes: page.count})
    }

    var elapsed: u64
    Threading.waitUntil("the device obtains a mesh preparation batch", func|streaming, ref elapsed|()->bool
    {
        return expect streaming.loader.tryBatch(func|streaming, ref elapsed|() fail
        {
            var clock: Time.Stopwatch
            clock.start()
            streaming.updateLevels(0)
            elapsed = clock.elapsedMicroseconds()
        })
    })
    Console.printf("classic cut: % pages, device request preparation % us, ticket already created %\n",
                   Pages, elapsed, mesh.levels[0].request.isValid())
    Swag.require(not mesh.levels[0].request.isValid(), "the device thread created every page dependency")

    let planner = unwrap streaming.planner
    let scheduler = unwrap planner.scheduler
    var gate = Sync.Event.create()
    var blocked: Swag.Work
    scheduler.submit(ref blocked, func|gate = ref gate|() { gate.wait() })
    defer
    {
        gate.signal()
        blocked.wait()
    }

    var encoded: Array!{u8}
    encodeGeometry(ref encoded, head, geometry)
    source.add("small", encoded.toSlice())
    let small = ref streaming.meshes[1]
    let next = streaming.loader.request({source: ref source, resource: "small", size: encoded.count})
    streaming.active.add(1)
    streaming.owners.add(next.id(), 1)
    small.request  = next
    small.stage    = .Whole
    small.seen     = true
    small.coverage = 1
    Threading.waitUntil("an independent base publishes while the cut worker is occupied", func|renderer = ref renderer, small|()->bool
    {
        discard expect renderer.serviceStreaming()
        return small.whole
    })

    Swag.require(not mesh.levels[0].request.isValid() and mesh.resident == 1)
    renderer.setMeshPriority(0, 0)
    gate.signal()
    blocked.wait()
    Threading.waitUntil("the paused cut leaves the preparation queue", func|renderer = ref renderer, planner|()->bool
    {
        discard expect renderer.serviceStreaming()
        return not planner.cuts.pending()
    })
    Swag.require(not mesh.levels[0].request.isValid() and mesh.resident == 1)

    // Reinstate the fine demand that the paused residency plan released.
    mesh.target = 0
    renderer.setMeshPriority(0, 1)
    Threading.waitUntil("the requested cut reaches residency", func|renderer = ref renderer, mesh|()->bool
    {
        discard expect renderer.serviceStreaming()
        return mesh.resident == 0
    })

    let gpu = ref renderer.primitives[0]
    Swag.require(renderer.meshLevels[gpu.levelFirst].indexCount == cast(u64, Pages) * geometry.indices.count)
}
