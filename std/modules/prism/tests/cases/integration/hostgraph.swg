#global private

using Core, Core.Math, Core.Threading

// A simulation update in the host graph reaches the same two views as a
// synchronous render of that updated world, before the host consumes the outputs.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene = screenCube()
    expect renderer.upload(ref scene)

    let expected = expect gpu.createTarget({width: 32, height: 24})
    let actual = expect gpu.createTarget({width: 32, height: 24})
    let expectedSide = expect gpu.createTarget({width: 20, height: 28})
    let actualSide = expect gpu.createTarget({width: 20, height: 28})
    defer
    {
        gpu.destroyTarget(actualSide)
        gpu.destroyTarget(expectedSide)
        gpu.destroyTarget(actual)
        gpu.destroyTarget(expected)
    }

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var side = camera
    side.orbit(Angle.fromDegrees(75), Angle.fromDegrees(20))
    let settings = RenderSettings{neutralLighting: true, toneMapper: .Clamp, samples: 1}
    let offset = Vector3{0.18, 0.1, 0}
    var reference: RenderWorld
    reference.extract(ref scene)
    reference.setTransform(reference.instanceOf(0), Matrix4x4.createTranslation(offset))
    let direct: [2] RenderView = [
        {view: renderer.createView(), target: expected, camera: camera, settings: settings},
        {view: renderer.createView(), target: expectedSide, camera: side, settings: settings}]
    expect renderer.renderViews(ref reference, direct)

    var world: RenderWorld
    var graph: TaskGraph
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    let animation = graph.add(func|ref world, ref scene|(_) { world.extract(ref scene) })
    const AcceptedOrigin = 41_u64
    let physics = graph.add(func|ref world, offset|(_)
    {
        world.setTransform(world.instanceOf(0), Matrix4x4.createTranslation(offset))
        world.originRevision = AcceptedOrigin
    })
    graph.precede(animation, physics)
    let hosted: [2] RenderView = [
        {view: renderer.createView(), target: actual, camera: camera, settings: settings,
         simulationTick: {value: 0, known: true}},
        {view: renderer.createView(), target: actualSide, camera: side, settings: settings,
         simulationTick: {value: 8, known: true}}]
    var reports: [2] ViewSubmission
    let completed = expect renderer.scheduleViews(ref graph, ref world, hosted, reports, [physics], workers: 1, executor: ref executor)
    var consumed = false
    let consumer = graph.addCaller(func|ref consumed, ref reports|(_)
    {
        Swag.require(reports[0].status == .Submitted and reports[1].status == .Submitted)
        consumed = true
    })
    graph.precede(completed, consumer)
    expect graph.run()
    Swag.require(consumed)

    world.originRevision = AcceptedOrigin + 1
    for ref report, index in reports
    {
        expect report.waitForUses(gpu)
        Swag.require(expect report.pollReady(gpu))
        let state = unwrap renderer.stateOf(hosted[index].view)
        state.frameProfiler.collect(gpu)
        let profile = unwrap renderer.frameStats(hosted[index].view)
        Swag.require(profile.submissionSerial == report.serial and profile.simulationTick.known)
        Swag.require(report.simulationTick.known and report.simulationTick.value == hosted[index].simulationTick.value)
        Swag.require(profile.simulationTick.value == report.simulationTick.value)
        Swag.require(report.originRevision == AcceptedOrigin and profile.originRevision == AcceptedOrigin)
        for ticket, queue in profile.tickets
        {
            Swag.require(ticket == report.tickets[queue])
        }
    }

    Swag.require(countDifferent(expect readTarget(gpu, actual), expect readTarget(gpu, expected)) == 0)
    Swag.require(countDifferent(expect readTarget(gpu, actualSide), expect readTarget(gpu, expectedSide)) == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

struct RejectedNativeBatch {}

struct QueueTraceDevice
{
    using base:        DeviceProxy
    owner:             u64
    tickets:           Array!{SubmitTicket}
    renderSerials:     Array!{u64}
    rejectAfter:       u64
    keepComputeQueue:  bool
    cancelAfterSubmit: maybe *TaskGraph
}

impl IDevice for QueueTraceDevice
{
    mtd impl features()->DeviceFeatures
    {
        var result = .device.features()

        // Exercise logical compute tickets even when Vulkan maps them to graphics.
        result.asyncCompute = result.asyncCompute or .keepComputeQueue
        return result
    }

    mtd impl submit(desc: SubmitDesc)->SubmitTicket fail
    {
        if .owner
        {
            Swag.require(Env.Process.currentThreadId() == .owner, "the host owns submission to this device")
        }

        if .rejectAfter and .tickets.count == .rejectAfter
        {
            fail RejectedNativeBatch{}
        }

        let ticket = try .device.submit(desc)
        if .owner
        {
            .tickets.add(ticket)
            .renderSerials.add(desc.trace.renderSerial)
        }

        if let graph = .cancelAfterSubmit where desc.trace.renderSerial
        {
            .cancelAfterSubmit = null
            graph.cancel()
        }

        return ticket
    }
}

// A host and Prism submit through the same executor and drain the issued work after the batch.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let native: IDevice = device
    var traced          = QueueTraceDevice{base: {device: native}}
    let gpu:    IDevice = ref traced
    let families        = [device.queueFamily(.Graphics), device.queueFamily(.Compute), device.queueFamily(.Transfer)]
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let scene           = screenCube()
    expect renderer.upload(ref scene)

    let primary = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(primary)
    let secondary = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(secondary)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let settings = RenderSettings{neutralLighting: true, samples: 1}
    let views: [2] RenderView = [
        {view: renderer.createView(), target: primary,   camera: camera, settings: settings},
        {view: renderer.createView(), target: secondary, camera: camera, settings: settings}]
    var world: RenderWorld
    world.extract(ref scene)

    var graph:    TaskGraph
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    let caller   = Env.Process.currentThreadId()
    let graphics = cast(u32, QueueKind.Graphics)
    var reports:      [2] ViewSubmission
    var transfer, compute, between, handoff: SubmitTicket
    var lastOnFamily: [3] u64
    graph.setRunnableTiming(true)
    defer traced.owner = 0
    for _ in 3
    {
        graph.reset()
        traced.tickets.clear()
        traced.renderSerials.clear()
        let previousTransfer = transfer.value
        let previousCompute  = compute.value
        let previousGraphics = device.graphicsTicket().value

        // Empty submissions exercise the real queue timelines without depending on a particular
        // shader or on ownership transfers of a buffer.
        let uploaded = graph.add(func|gpu, ref traced, ref transfer|(_) fail
        {
            if not traced.owner
            {
                traced.owner = Env.Process.currentThreadId()
            }

            transfer = try gpu.submit({queue: .Transfer, lists: []})
        })
        graph.pin(uploaded, ref executor)
        let computed = graph.add(func|gpu, ref transfer, ref compute|(_) fail
        {
            compute = try gpu.submit({queue: .Compute, lists: [], waits: [transfer]})
        })
        graph.pin(computed, ref executor)
        graph.precede(uploaded, computed)

        let mainDrawn = expect renderer.scheduleViews(ref graph, ref world, views[until 1], reports[until 1],
                                                      [computed], executor: ref executor)
        let checkpoint = graph.add(func|gpu, ref reports, ref between, graphics|(_) fail
        {
            let report = reports[0]
            Swag.require(report.status == .Submitted and report.tickets[graphics].isValid())
            between = try gpu.submit({lists: [], waits: [report.tickets[graphics]]})
        })
        graph.pin(checkpoint, ref executor)
        graph.precede(mainDrawn, checkpoint)
        let sideDrawn = expect renderer.scheduleViews(ref graph, ref world, views[1 until 2], reports[1 until 2],
                                                      [checkpoint], executor: ref executor)
        let consume = graph.add(func|gpu, ref compute, ref reports, ref between, ref handoff, graphics|(_) fail
        {
            Swag.require(reports[0].status == .Submitted and reports[1].status == .Submitted)
            let first  = reports[0].tickets[graphics]
            let second = reports[1].tickets[graphics]
            Swag.require(first.isValid() and between.value > first.value and second.value > between.value)
            handoff = try gpu.submit({lists: [], waits: [compute, first, second]})
        })
        graph.pin(consume, ref executor)
        graph.precede(sideDrawn, consume)
        expect graph.run()

        Swag.require(traced.owner != caller and
                     transfer.value > previousTransfer and
                     compute.value > previousCompute)
        Swag.require(traced.tickets.count >= 6 and
                     traced.tickets.front() == transfer and
                     traced.tickets[1] == compute and
                     Slice.contains(traced.tickets.toSlice(), between) and
                     traced.tickets.back() == handoff)
        for ticket in traced.tickets
        {
            // Different queue roles can signal the same native timeline.
            let family = families[cast(u32, ticket.queue)]
            let first  = Slice.findLinear(families, family)
            Swag.require(ticket.value > lastOnFamily[first])
            lastOnFamily[first] = ticket.value
        }

        for report in reports
        {
            let ticket = report.tickets[graphics]
            Swag.require(Slice.contains(traced.tickets.toSlice(), ticket))
            for observed, index in traced.tickets where observed == ticket
            {
                Swag.require(traced.renderSerials[index] == report.serial)
            }
        }

        Swag.require(reports[0].tickets[graphics].value > previousGraphics and handoff.value > reports[1].tickets[graphics].value)
        let issued = traced.tickets.count
        graph.reset()
        let drain = graph.add(func|gpu, ref traced, handoff|(_) fail
        {
            Swag.require(Env.Process.currentThreadId() == traced.owner)
            try gpu.wait(handoff)
        })
        graph.pin(drain, ref executor)
        expect graph.run()
        Swag.require(traced.tickets.count == issued)
        Swag.require(gpu.isComplete(transfer) and gpu.isComplete(compute))
        for report, index in reports
        {
            Swag.require(expect report.pollReady(gpu))
            let state = unwrap renderer.stateOf(views[index].view)
            state.frameProfiler.collect(gpu)
            let stats = unwrap renderer.frameStats(views[index].view)
            Swag.require(stats.submissionSerial == report.serial and stats.droppedJobs == 0)
            var dispatch, submit: JobTiming
            for job in stats.jobs where not job.parent
            {
                if job.name == "submit executor dispatch"
                {
                    dispatch = job
                }
                else if job.name == "submit"
                {
                    submit = job
                }
            }
            let dispatchNs = stats.startNs + cast(u64, dispatch.startMs * 1_000_000 + 0.5)
            Swag.require(dispatch.readyNs != 0 and dispatch.readyNs <= dispatchNs and dispatch.cpuMs == 0)
            Swag.require(dispatch.thread == traced.owner and submit.thread == traced.owner and dispatch.startMs <= submit.startMs)
        }
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// Reverse a cancelled native batch and check the histories of both logical views on retry.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    var graph:  TaskGraph
    let native: IDevice = device
    var traced          = QueueTraceDevice{base: {device: native}}
    let gpu:    IDevice = ref traced
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let rendererPtr     = ref renderer
    let scene           = screenCube()
    expect renderer.upload(ref scene)
    let mainTarget = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(mainTarget)
    let sideTarget = expect gpu.createTarget({width: 20, height: 16})
    defer gpu.destroyTarget(sideTarget)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var sideCamera = camera
    sideCamera.yaw = Angle.fromDegrees(35)
    let settings = RenderSettings{samples: 1, screenSpace: {enabled: true, occlusion: {enabled: false},
                                 reflections: {enabled: false}, antiAliasing: {enabled: true}}}
    var views: [2] RenderView = [
        {view: renderer.createView(), target: mainTarget, camera: camera, settings: settings,
         simulationTick: {value: 0, known: true}},
        {view: renderer.createView(), target: sideTarget, camera: sideCamera, settings: settings,
         simulationTick: {value: 1, known: true}}]
    var world: RenderWorld
    world.extract(ref scene)
    world.originRevision = 42
    var reports: [2] ViewSubmission
    expect renderer.renderViews(ref world, views, reports)
    let baseline = reports[1].serial
    let graphics = cast(u32, QueueKind.Graphics)
    let mainHistory = unwrap renderer.stateOf(views[0].view)
    let sideHistory = unwrap renderer.stateOf(views[1].view)
    let mainProjection = mainHistory.temporal.viewProjection
    let sideProjection = sideHistory.temporal.viewProjection
    let mainFrame = mainHistory.temporal.frameIndex
    let sideFrame = sideHistory.temporal.frameIndex
    Swag.require(mainHistory.temporal.finished and sideHistory.temporal.finished)
    Swag.require(not Memory.bytesEqual(ref mainProjection, ref sideProjection))
    views[0].camera.yaw = Angle.fromDegrees(15)
    views[1].camera.yaw = Angle.fromDegrees(70)

    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    defer traced.owner = 0
    traced.cancelAfterSubmit = ref graph
    let owner = graph.add(func|ref traced|(_) { traced.owner = Env.Process.currentThreadId() })
    graph.pin(owner, ref executor)
    let done      = expect renderer.scheduleViews(ref graph, ref world, views, reports, [owner], workers: 1, executor: ref executor)
    var inspected = false
    let inspect   = graph.addCaller(func|ref reports, ref inspected, rendererPtr, graphics, baseline|(job)
    {
        Swag.require(job.isCancelled())
        Swag.require(not rendererPtr.viewBatch.owner.isValid() and not rendererPtr.enteredView.state)
        Swag.require(reports[0].status == .Submitted and
                     reports[0].serial == baseline + 1 and
                     reports[0].tickets[graphics].isValid())
        Swag.require(reports[1].status == .Skipped and not reports[1].serial)
        for ticket in reports[1].tickets
        {
            Swag.require(not ticket.isValid())
        }

        inspected = true
    })
    graph.precede(done, inspect)
    graph.keepOnCancel(inspect)
    expect graph.run()
    Swag.require(inspected and not traced.cancelAfterSubmit and traced.owner != Env.Process.currentThreadId())
    let prefix = reports[0]
    Swag.require(prefix.originRevision == 42 and prefix.simulationTick.known and not prefix.simulationTick.value)
    Swag.require(Slice.contains(traced.tickets.toSlice(), prefix.tickets[graphics]))
    for serial in traced.renderSerials where serial
    {
        Swag.require(serial == prefix.serial)
    }

    let acceptedProjection = mainHistory.temporal.viewProjection
    Swag.require(mainHistory.temporal.finished and mainHistory.temporal.frameIndex == mainFrame + 1 and
                 Memory.bytesEqual(ref mainHistory.temporal.previousViewProjection, ref mainProjection))
    Swag.require(not Memory.bytesEqual(ref acceptedProjection, ref mainProjection))
    Swag.require(sideHistory.temporal.finished and sideHistory.temporal.frameIndex == sideFrame and
                 Memory.bytesEqual(ref sideHistory.temporal.viewProjection, ref sideProjection))

    graph.reset()
    world.originRevision = 43
    views[1].camera.yaw = Angle.fromDegrees(55)
    views[0].camera.yaw = Angle.fromDegrees(25)
    swap(ref views[0], ref views[1])
    discard expect renderer.scheduleViews(ref graph, ref world, views, reports, workers: 1, executor: ref executor)
    expect graph.run()

    Swag.require(sideHistory.temporal.valid and sideHistory.temporal.frameIndex == sideFrame + 1 and
                 Memory.bytesEqual(ref sideHistory.temporal.previousViewProjection, ref sideProjection))
    Swag.require(mainHistory.temporal.valid and mainHistory.temporal.frameIndex == mainFrame + 2 and
                 Memory.bytesEqual(ref mainHistory.temporal.previousViewProjection, ref acceptedProjection))
    expect prefix.waitForUses(gpu)
    Swag.require(expect prefix.pollReady(gpu))
    var lastTicket = prefix.tickets[graphics].value
    for retry, index in reports
    {
        Swag.require(retry.status == .Submitted and retry.serial == prefix.serial + index + 1 and retry.originRevision == 43)
        Swag.require(retry.simulationTick.known and retry.simulationTick.value == views[index].simulationTick.value)
        Swag.require(retry.tickets[graphics].value > lastTicket and Slice.contains(traced.tickets.toSlice(), retry.tickets[graphics]))
        lastTicket = retry.tickets[graphics].value
        expect retry.waitForUses(gpu)
        Swag.require(expect retry.pollReady(gpu))
        let state = unwrap renderer.stateOf(views[index].view)
        state.frameProfiler.collect(gpu)
        let stats = unwrap renderer.frameStats(views[index].view)
        Swag.require(stats.submissionSerial == retry.serial and stats.tickets == retry.tickets)
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

struct NativeTicketProbePass {}

impl IRenderPass for NativeTicketProbePass
{
    mtd impl record(_: *const RenderGraph, _: *CommandList, _: GraphItems) {}
}

// A failed view output still hands the host accepted tickets from every queue.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let native: IDevice = device
    var traced          = QueueTraceDevice{base: {device: native}, keepComputeQueue: true}
    let gpu:    IDevice = ref traced
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let graph           = ref renderer.graph

    var pass:      NativeTicketProbePass
    let recorders: [4] IRenderPass = [ref pass, ref pass, ref pass, ref pass]
    graph.begin()

    // Barrier passes stay live without shaders or resources. Alternating queues splits the batches.
    for queue in [QueueKind.Graphics, QueueKind.Compute, QueueKind.Graphics, QueueKind.Compute]
    {
        discard graph.addPass("ticket probe", .Barriers, queue)
    }

    let pieces = expect renderer.beginViewExecution(recorders, null)
    graph.recordPieces(pieces, recorders)
    traced.owner       = Env.Process.currentThreadId()
    traced.rejectAfter = 3
    var report = ViewSubmission{status: .Failed}
    requireError(try renderer.endViewExecution(recorders, submission: ref report), RejectedNativeBatch)
    traced.rejectAfter = 0

    Swag.require(traced.tickets.count == 3 and report.status == .Failed)
    let graphics = report.tickets[cast(u32, QueueKind.Graphics)]
    let compute  = report.tickets[cast(u32, QueueKind.Compute)]
    Swag.require(graphics.isValid() and graphics.queue == .Graphics and graphics == traced.tickets[2])
    Swag.require(compute.isValid() and compute.queue == .Compute and compute == traced.tickets[1])
    Swag.require(traced.tickets[0].queue == .Graphics and graphics.value > traced.tickets[0].value)
    Swag.require(not report.tickets[cast(u32, QueueKind.Transfer)].isValid())
    Swag.require(not (expect report.pollReady(native)))

    let handoff = expect gpu.submit({queue: .Transfer, lists: [], waits: [graphics, compute]})
    expect report.waitForUses(native)
    Swag.require(native.isComplete(graphics) and native.isComplete(compute))
    expect native.wait(handoff)
    Swag.require(native.isComplete(handoff) and not (expect report.pollReady(native)))
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// Independent host graphs share a submission owner without sharing cancellation.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let native: IDevice = device
    var traced          = QueueTraceDevice{base: {device: native}}
    let gpu:    IDevice = ref traced
    let options = RendererOptions{quality: .Reference, cook: {enabled: false}}
    var firstRenderer  = expect Renderer.create(gpu, options)
    var secondRenderer = expect Renderer.create(gpu, options)
    let firstTarget = expect gpu.createTarget({width: 20, height: 16})
    defer gpu.destroyTarget(firstTarget)
    let secondTarget = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(secondTarget)
    let settings = RenderSettings{neutralLighting: true, samples: 1}
    let firstView: [1] RenderView = [{view: firstRenderer.createView(), target: firstTarget, settings: settings}]
    let secondView: [1] RenderView = [{view: secondRenderer.createView(), target: secondTarget, settings: settings}]
    var firstWorld, secondWorld: RenderWorld
    firstWorld.originRevision  = 17
    secondWorld.originRevision = 21
    var first, second: TaskGraph
    var release: Sync.Event
    var gate: Swag.Work
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    defer traced.owner = 0
    var transfer, compute, drained: SubmitTicket
    var prefix, skipped, independent: [1] ViewSubmission
    let graphics = cast(u32, QueueKind.Graphics)

    let uploaded = first.add(func|gpu, ref transfer|(_) fail
    {
        transfer = try gpu.submit({queue: .Transfer, lists: []})
    })
    first.pin(uploaded, ref executor)
    let accepted = expect firstRenderer.scheduleViews(ref first, ref firstWorld, firstView, prefix, [uploaded], executor: ref executor)
    let stop = first.add(func|ref prefix, graphics|(job)
    {
        Swag.require(prefix[0].status == .Submitted and prefix[0].tickets[graphics].isValid())
        job.graph().cancel()
    })
    first.pin(stop, ref executor)
    first.precede(accepted, stop)
    discard expect firstRenderer.scheduleViews(ref first, ref firstWorld, firstView, skipped, [stop], executor: ref executor)

    let computed = second.add(func|gpu, ref transfer, ref compute|(_) fail
    {
        Swag.require(transfer.isValid())
        compute = try gpu.submit({queue: .Compute, lists: [], waits: [transfer]})
    })
    second.pin(computed, ref executor)
    let resumed = second.addCaller(func(job) { Swag.require(not job.isCancelled()) })
    second.precede(computed, resumed)
    let rendered = expect secondRenderer.scheduleViews(ref second, ref secondWorld, secondView, independent, [resumed], executor: ref executor)
    let consume  = second.add(func|gpu, ref compute, ref independent, ref drained, graphics|(_) fail
    {
        Swag.require(independent[0].status == .Submitted and independent[0].tickets[graphics].isValid())
        drained = try gpu.submit({lists: [], waits: [compute, independent[0].tickets[graphics]]})
    })
    second.pin(consume, ref executor)
    second.precede(rendered, consume)

    release.init()
    gate.submit(func|ref traced, ref release|()
    {
        traced.owner = Env.Process.currentThreadId()
        release.wait()
    }, executor: ref executor)
    first.start()
    second.start()
    release.signal()
    gate.wait()
    expect first.join()
    Swag.require(not second.isDone())
    expect second.join()

    Swag.require(traced.owner != Env.Process.currentThreadId())
    Swag.require(Slice.contains(traced.tickets.toSlice(), prefix[0].tickets[graphics]))
    Swag.require(Slice.contains(traced.tickets.toSlice(), independent[0].tickets[graphics]))
    Swag.require(prefix[0].serial == 1 and prefix[0].originRevision == 17)
    Swag.require(independent[0].serial == 1 and independent[0].originRevision == 21)
    Swag.require(skipped[0].status == .Skipped and skipped[0].serial == 0)
    for ticket in skipped[0].tickets
    {
        Swag.require(not ticket.isValid())
    }

    Swag.require(traced.tickets.count >= 5 and traced.tickets[0] == transfer and traced.tickets[1] == compute)
    let families = [device.queueFamily(.Graphics), device.queueFamily(.Compute), device.queueFamily(.Transfer)]
    var lastOnFamily: [3] u64
    for ticket in traced.tickets
    {
        let owner = Slice.findLinear(families, families[cast(u32, ticket.queue)])
        Swag.require(ticket.value > lastOnFamily[owner])
        lastOnFamily[owner] = ticket.value
    }

    let issued = traced.tickets.count
    first.reset()
    let drain = first.add(func|gpu, ref traced, ref prefix, drained|(_) fail
    {
        Swag.require(Env.Process.currentThreadId() == traced.owner)
        try prefix[0].waitForUses(gpu)
        try gpu.wait(drained)
    })
    first.pin(drain, ref executor)
    expect first.run()
    Swag.require(traced.tickets.count == issued and gpu.isComplete(transfer) and gpu.isComplete(compute))
    Swag.require(expect prefix[0].pollReady(gpu) and expect independent[0].pollReady(gpu))
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
