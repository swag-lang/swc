#global private

using Core, Core.Math, Core.Threading

struct HostGraphOverlay
{
    graph:       *TaskGraph
    device:      u64
    declares:    u32
    recordings: u32
    cancel:      bool
}

impl IRenderOverlay for HostGraphOverlay
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, overlay: *OverlayGraph) fail
    {
        .device = Env.Process.currentThreadId()
        .declares += 1
        discard overlay.addScreenDraw("host graph checkpoint", me)
    }

    mtd impl release(_: IDevice)
    {
    }
}

impl IOverlayRecorder for HostGraphOverlay
{
    mtd impl record(_: *CommandList)
    {
        .recordings += 1
        if .cancel
        {
            .graph.cancel()
        }
    }
}

struct HostPhysicsFailure
{
    step: u32
}

// Host work can already occupy every pool worker. The caller that joins the
// graph still helps with its recording jobs while the separate executor submits.
func runWithOccupiedWorkers(graph: *TaskGraph)
{
    let count = Swag.workerCount()
    if Swag.jit() or not count
    {
        expect graph.run()
        return
    }

    var workers: Array!{*Swag.Work}
    var occupied: Swag.AtomicValue!{u32}
    var release: Sync.Event
    release.init(manual: true)
    var allBusy = Sync.Event.create()
    defer
    {
        release.signal()
        for work in workers
        {
            work.wait()
            Memory.delete(work)
        }
    }

    for _ in count
    {
        let work = Memory.new!{Swag.Work}()
        workers.add(work)
        work.submit(func|ref occupied, ref allBusy, ref release, count|()
        {
            if occupied.add(1) + 1 == count
            {
                allBusy.signal()
            }

            release.wait()
        })
    }

    allBusy.wait()
    expect graph.run()
}

#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene = screenCube()
    scene.lights.add(Light{kind: .Directional, intensity: 3})
    scene.nodes.add(Node{light: 0})
    scene.roots.add(1)
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    let second = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(second)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    var world: RenderWorld
    var graph: TaskGraph
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    let caller = Env.Process.currentThreadId()
    var overlay = HostGraphOverlay{graph: ref graph}
    let overlays: [1] IRenderOverlay = [ref overlay]
    let settings = RenderSettings{neutralLighting: true, samples: 1}
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: target, settings: settings, overlays: overlays},
        {view: renderer.createView(), camera: camera, target: second, settings: settings}]
    var reports: [2] ViewSubmission
    let animation = graph.add(func|ref world, ref scene|(_) { world.extract(ref scene) })
    let physics = graph.add(func|ref world|(_)
    {
        world.setTransform(world.instanceOf(0), Matrix4x4.createTranslation({0.05, 0, 0}))
        world.originRevision = 17
    })
    graph.precede(animation, physics)
    let drawn = expect renderer.scheduleViews(ref graph, ref world, views, reports, [physics], workers: 1, executor: ref executor)
    let rendererPtr = ref renderer
    var observed = false
    let consume = graph.addCaller(func|rendererPtr, ref reports, ref observed, gpu|(_) fail
    {
        Swag.require(try reports[0].pollReady(gpu) and try reports[1].pollReady(gpu))
        Swag.require(reports[0].serial + 1 == reports[1].serial and reports[0].serial != 0)
        Swag.require(reports[0].originRevision == 17 and reports[1].originRevision == 17)
        Swag.require(rendererPtr.recordedDraws.items.count != 0)
        observed = true
    })
    graph.precede(drawn, consume)
    expect graph.run()
    Swag.require(observed and overlay.declares == 1 and overlay.recordings == 1 and overlay.device != caller)

    graph.reset()
    overlay.cancel = true
    views[0].settings.neutralLighting = false
    views[0].settings.shadows.enabled = true
    views[0].settings.shadows.softShadows = false
    views[0].settings.shadows.virtual.enabled = true
    views[0].settings.shadows.virtual.poolSize = 512
    discard expect renderer.scheduleViews(ref graph, ref world, views, reports, workers: 1, executor: ref executor)
    runWithOccupiedWorkers(ref graph)
    Swag.require(overlay.declares == 2 and overlay.recordings == 2)
    Swag.require(reports[0].status == .Failed and reports[0].serial != 0 and reports[0].originRevision == 17)
    Swag.require(reports[1].status == .Skipped and reports[1].serial == 0 and reports[1].originRevision == 0)
    Swag.require(not renderer.enteredView.state and not renderer.viewBatch.owner.isValid())
    Swag.require(not renderer.graph.profiler and renderer.settings.samples == 4)
    let state = unwrap renderer.stateOf(views[0].view)
    Swag.require(state.shadows.virtual.frames.count > 0 and state.shadows.virtual.clearState)
    for frame in state.shadows.virtual.frames
    {
        Swag.require(not frame.pending)
    }

    views[0].settings = settings

    graph.reset()
    overlay.cancel = false
    let failed = graph.add(func(_) fail { fail HostPhysicsFailure{3} })
    discard expect renderer.scheduleViews(ref graph, ref world, views, reports, [failed])
    requireError(try graph.run(), HostPhysicsFailure)
    Swag.require(reports[0].status == .Skipped and reports[1].status == .Skipped)
    Swag.require(overlay.declares == 2 and overlay.recordings == 2)

    expect renderer.renderViews(ref world, views, reports)
    Swag.require(overlay.declares == 3 and overlay.recordings == 3 and overlay.device == caller)
    Swag.require(reports[0].status == .Submitted and reports[1].status == .Submitted)
}

#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene = screenCube()
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var world: RenderWorld
    world.extract(ref scene)
    let views: [1] RenderView = [{view: renderer.createView(), camera: camera, target: target,
                                 settings: {neutralLighting: true, samples: 1}}]
    var reports: [1] ViewSubmission
    var graph: TaskGraph
    let first = expect renderer.scheduleViews(ref graph, ref world, views, reports)
    let update = graph.addCaller(func|ref reports, gpu|(_) fail
    {
        Swag.require(reports[0].serial != 0 and try reports[0].pollReady(gpu))
        Swag.require(reports[0].tickets[cast(u32, QueueKind.Graphics)].isValid())
        fail HostPhysicsFailure{3}
    })
    graph.precede(first, update)
    discard expect renderer.scheduleViews(ref graph, ref world, views, reports, [update])

    requireError(try graph.run(), HostPhysicsFailure)
    Swag.require(reports[0].status == .Skipped and reports[0].serial == 0)
    for ticket in reports[0].tickets
    {
        Swag.require(not ticket.isValid())
    }

    // Rejected scheduling adds no jobs and must leave the preceding batch's tickets readable.
    graph.reset()
    device.holdQueues = true
    expect renderer.renderViews(ref world, views, reports)
    let previous = reports[0]
    let ready    = expect previous.pollReady(gpu)
    Swag.require(not ready and previous.status == .Submitted)

    let empty = views[until 0]
    requireError(try renderer.scheduleViews(ref graph, ref world, empty, reports), Errors.BadParameterError)
    Swag.require(graph.count() == 0)

    // A caller job keeps the graph active until the host joins it.
    let host = graph.addCaller(func(_) {})
    graph.start()
    Swag.require(not graph.isDone())
    requireError(try renderer.scheduleViews(ref graph, ref world, views, reports, [host]), Errors.BadParameterError)

    expect graph.join()
    Swag.require(graph.isDone())
    requireError(try renderer.scheduleViews(ref graph, ref world, views, reports, [host]), Errors.BadParameterError)
    Swag.require(graph.count() == 1)
    Swag.require(reports[0].status == .Submitted and reports[0].serial == previous.serial)
    for ticket, index in previous.tickets
    {
        Swag.require(reports[0].tickets[index] == ticket)
    }

    // A standalone frame can still own the renderer when a scheduled batch starts.
    scope
    {
        renderer.deviceThread = ref executor
        defer
        {
            renderer.finishFrames()
            renderer.deviceThread = null
        }

        let standalone = RenderView{camera: camera, target: target, settings: views[0].settings}
        expect renderer.renderPrepared(ref world, func||(_: TaskJob) fail {}, standalone,
                                       onComplete: func||(failure: maybe any) { Swag.require(not failure) })
        Swag.require(renderer.hasFrameInFlight())
        graph.reset()
        discard expect renderer.scheduleViews(ref graph, ref world, views, reports)
        requireError(try graph.run(), Errors.BadParameterError,
                     message: "finish the previous Prism frame before entering a host view batch")
        Swag.require(reports[0].status == .Submitted and reports[0].serial == previous.serial)
        for ticket, index in previous.tickets
        {
            Swag.require(reports[0].tickets[index] == ticket)
        }
    }

    expect reports[0].waitForUses(gpu)
    Swag.require(expect reports[0].pollReady(gpu))

    graph.reset()
    var prepared = false
    var cleaned  = false
    let prepare  = graph.addCaller(func|ref prepared|(_) { prepared = true })
    let finished = expect renderer.scheduleViews(ref graph, ref world, views, reports, [prepare], executor: ref executor)
    let cleanup  = graph.addCaller(func|ref reports, ref cleaned|(job)
    {
        Swag.require(job.isCancelled())
        Swag.require(reports[0].status == .Skipped and reports[0].serial == 0)
        for ticket in reports[0].tickets
        {
            Swag.require(not ticket.isValid())
        }

        cleaned = true
    })
    graph.precede(finished, cleanup)
    graph.keepOnCancel(cleanup)
    let submissions = device.submissions.count
    graph.start()
    graph.cancel()
    expect graph.join()
    Swag.require(cleaned and not prepared and device.submissions.count == submissions)
    Swag.require(not renderer.viewBatch.owner.isValid())

    graph.reset()
    discard expect renderer.scheduleViews(ref graph, ref world, views, reports, executor: ref executor)
    expect graph.run()
    Swag.require(reports[0].status == .Submitted and reports[0].serial == previous.serial + 1)
    expect reports[0].waitForUses(gpu)

    requireError(try renderer.renderViews(ref world, empty, reports), Errors.BadParameterError)
    Swag.require(reports[0].status == .Skipped and reports[0].serial == 0)
    for ticket in reports[0].tickets
    {
        Swag.require(not ticket.isValid())
    }
}

// After cancellation, reversing the next batch keeps the last submitted history of each view.
#test
{
    var graph:  TaskGraph
    var overlay         = HostGraphOverlay{graph: ref graph}
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene           = screenCube()
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    let second = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(second)

    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let overlays: [1] IRenderOverlay = [ref overlay]
    let settings = RenderSettings{samples: 1, screenSpace: {enabled: true, antiAliasing: {enabled: true}}}
    var views:    [2] RenderView     = [
        {view: renderer.createView(), camera: camera, target: target, settings: settings, overlays: overlays},
        {view: renderer.createView(), camera: camera, target: second, settings: settings}]
    var reports: [2] ViewSubmission
    views[1].camera.yaw = Angle.fromDegrees(35)
    expect renderer.renderViews(ref world, views, reports)
    let prefix = unwrap renderer.stateOf(views[0].view)
    let tail   = unwrap renderer.stateOf(views[1].view)
    let prefixProjection = prefix.temporal.viewProjection.m[0, 0]
    let tailProjection   = tail.temporal.viewProjection.m[0, 0]
    let tailFrame = tail.temporal.frameIndex
    Swag.require(prefix.temporal.finished and tail.temporal.finished and prefixProjection != tailProjection)

    overlay.recordings = 0
    views[0].camera.yaw = Angle.fromDegrees(15)
    views[1].camera.yaw = Angle.fromDegrees(70)
    device.afterSubmit = func|ref graph, ref overlay|()
    {
        if overlay.recordings != 0
        {
            graph.cancel()
        }
    }

    discard expect renderer.scheduleViews(ref graph, ref world, views, reports)
    expect graph.run()
    device.afterSubmit = null

    Swag.require(overlay.recordings == 1)
    Swag.require(reports[0].serial == 3 and expect reports[0].pollReady(gpu))
    Swag.require(reports[1].status == .Skipped and reports[1].serial == 0)
    Swag.require(not renderer.enteredView.state and not renderer.viewBatch.owner.isValid())
    Swag.require(prefix.temporal.finished and prefix.temporal.previousViewProjection.m[0, 0] == prefixProjection)
    Swag.require(tail.temporal.finished and tail.temporal.frameIndex == tailFrame and tail.temporal.viewProjection.m[0, 0] == tailProjection)
    let acceptedFrame      = prefix.temporal.frameIndex
    let acceptedProjection = prefix.temporal.viewProjection.m[0, 0]
    Swag.require(acceptedProjection != prefixProjection and acceptedProjection != tailProjection)

    views[1].camera.yaw = Angle.fromDegrees(55)
    swap(ref views[0], ref views[1])
    expect renderer.renderViews(ref world, views, reports)
    Swag.require(reports[0].status == .Submitted and reports[0].serial == 4)
    Swag.require(reports[1].status == .Submitted and reports[1].serial == 5)
    Swag.require(tail.temporal.valid and tail.temporal.frameIndex == tailFrame + 1 and tail.temporal.previousViewProjection.m[0, 0] == tailProjection)
    Swag.require(tail.temporal.viewProjection.m[0, 0] != tailProjection)
    Swag.require(prefix.temporal.valid and prefix.temporal.frameIndex == acceptedFrame + 1 and
                 prefix.temporal.previousViewProjection.m[0, 0] == acceptedProjection)
}

// Consecutive batches release CPU ownership even while the preceding GPU ticket is pending.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let rendererPtr = ref renderer
    let mainTarget = expect gpu.createTarget({width: 20, height: 16})
    defer gpu.destroyTarget(mainTarget)
    let sideTarget = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(sideTarget)
    let settings = RenderSettings{neutralLighting: true, samples: 1}
    let main: [1] RenderView = [{view: renderer.createView(), target: mainTarget, settings: settings,
                                simulationTick: {value: 23, known: true}}]
    let side: [1] RenderView = [{view: renderer.createView(), target: sideTarget, settings: settings,
                                simulationTick: {value: 24, known: true}}]
    var world: RenderWorld
    var graph: TaskGraph
    var report, skipped: [1] ViewSubmission
    var earlier: ViewSubmission
    let graphics = cast(u32, QueueKind.Graphics)
    world.originRevision = 41
    device.holdQueues = true
    defer device.completeAll()

    let first = expect renderer.scheduleViews(ref graph, ref world, main, report, executor: ref executor)
    let advance = graph.addCaller(func|rendererPtr, ref report, ref earlier, ref world, gpu|(_) fail
    {
        Swag.require(not rendererPtr.viewBatch.owner.isValid() and not rendererPtr.enteredView.state)
        earlier = report[0]
        Swag.require(earlier.status == .Submitted and earlier.originRevision == 41)
        Swag.require(earlier.simulationTick.known and earlier.simulationTick.value == 23)
        Swag.require(not (try earlier.pollReady(gpu)))
        world.originRevision = 42
    })
    graph.precede(first, advance)
    let second = expect renderer.scheduleViews(ref graph, ref world, side, report, [advance], executor: ref executor)
    let stop = graph.addCaller(func|rendererPtr, ref report, ref earlier, ref skipped, gpu, graphics|(job) fail
    {
        Swag.require(not rendererPtr.viewBatch.owner.isValid() and not rendererPtr.enteredView.state)
        let current = report[0]
        Swag.require(current.status == .Submitted and current.serial == earlier.serial + 1 and current.originRevision == 42)
        Swag.require(current.simulationTick.known and current.simulationTick.value == 24)
        Swag.require(current.tickets[graphics].value > earlier.tickets[graphics].value)
        Swag.require(not (try earlier.pollReady(gpu)) and not (try current.pollReady(gpu)))
        skipped[0] = current
        job.graph().cancel()
    })
    graph.precede(second, stop)
    discard expect renderer.scheduleViews(ref graph, ref world, main, skipped, [stop], executor: ref executor)
    runWithOccupiedWorkers(ref graph)

    Swag.require(not renderer.viewBatch.owner.isValid() and not renderer.enteredView.state)
    Swag.require(report[0].status == .Submitted and renderer.acceptedViewSerial == report[0].serial)
    Swag.require(skipped[0].status == .Skipped and skipped[0].serial == 0)
    for ticket in skipped[0].tickets
    {
        Swag.require(not ticket.isValid())
    }

    expect earlier.waitForUses(gpu)
    Swag.require(expect earlier.pollReady(gpu) and not (expect report[0].pollReady(gpu)))
    device.completeAll()
    Swag.require(expect report[0].pollReady(gpu))
}

// Device work waits for a running executor, even when the host builds its graph first.
#test
{
    if Swag.jit()
    {
        return
    }

    var executor: Swag.Executor
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var graph: TaskGraph
    var world: RenderWorld
    var overlay = HostGraphOverlay{graph: ref graph}
    let overlays: [1] IRenderOverlay = [ref overlay]
    let views: [1] RenderView = [{view: renderer.createView(), target: target, overlays: overlays,
                                 settings: {neutralLighting: true, samples: 1}}]
    var reports: [1] ViewSubmission

    device.holdQueues = true
    expect renderer.renderViews(ref world, views, reports)
    let previous = reports[0]
    let before   = device.batches.count
    Swag.require(previous.status == .Submitted and not (expect previous.pollReady(gpu)))

    let update = graph.addCaller(func|ref world|(_) { world.originRevision = 17 })
    discard expect renderer.scheduleViews(ref graph, ref world, views, reports, [update], executor: ref executor)
    requireError(try graph.run(), Errors.BadParameterError, message: "a host view batch needs a running device executor")
    Swag.require(world.originRevision == 17 and graph.isDone())
    Swag.require(overlay.declares == 1 and overlay.recordings == 1 and device.batches.count == before)
    Swag.require(reports[0].status == .Submitted and reports[0].serial == previous.serial and reports[0].tickets == previous.tickets)
    expect reports[0].waitForUses(gpu)

    graph.reset()
    var deviceOwner: u64
    let owner = graph.add(func|ref deviceOwner|(_) { deviceOwner = Env.Process.currentThreadId() })
    graph.pin(owner, ref executor)
    discard expect renderer.scheduleViews(ref graph, ref world, views, reports, [owner], executor: ref executor)
    executor.start()
    defer executor.close()
    expect graph.run()
    Swag.require(deviceOwner != Env.Process.currentThreadId() and overlay.device == deviceOwner)
    Swag.require(overlay.declares == 2 and overlay.recordings == 2 and device.batches.count > before)
    Swag.require(reports[0].status == .Submitted and reports[0].serial == previous.serial + 1 and reports[0].originRevision == 17)
    expect reports[0].waitForUses(gpu)
}

// A busy renderer rejects a second host graph on the same executor and preserves its report.
#test
{
    var owner:    u64
    var release:  Sync.Event
    var gate:     Swag.Work
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    if not executor.isStarted()
    {
        return
    }

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let firstTarget = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(firstTarget)
    let secondTarget = expect gpu.createTarget({width: 20, height: 16})
    defer gpu.destroyTarget(secondTarget)
    var world: RenderWorld
    var first, competing: TaskGraph
    var overlay = HostGraphOverlay{graph: ref first}
    let overlays: [1] IRenderOverlay = [ref overlay]
    let settings = RenderSettings{neutralLighting: true, samples: 1}
    let main:  [1] RenderView = [{view: renderer.createView(), target: firstTarget,  settings: settings, overlays: overlays}]
    let extra: [1] RenderView = [{view: renderer.createView(), target: secondTarget, settings: settings}]
    var mainReport, extraReport: [1] ViewSubmission

    device.holdQueues = true
    expect renderer.renderViews(ref world, extra, extraReport)
    let previous = extraReport[0]
    let graphics = cast(u32, QueueKind.Graphics)
    Swag.require(previous.status == .Submitted and previous.tickets[graphics].isValid())
    discard expect renderer.scheduleViews(ref first, ref world, main, mainReport, executor: ref executor)
    discard expect renderer.scheduleViews(ref competing, ref world, extra, extraReport, executor: ref executor)

    // Queue both entry jobs before the first can enqueue any of its children.
    release.init()
    gate.submit(func|ref release, ref owner|()
    {
        owner = Env.Process.currentThreadId()
        release.wait()
    }, executor: ref executor)
    first.start()
    competing.start()
    release.signal()
    gate.wait()

    requireError(try competing.join(), Errors.BadParameterError,
                 message: "finish the previous Prism frame before entering a host view batch")
    Swag.require(extraReport[0].status == .Submitted and extraReport[0].serial == previous.serial)
    for ticket, index in previous.tickets
    {
        Swag.require(extraReport[0].tickets[index] == ticket)
    }

    expect first.join()
    Swag.require(overlay.declares == 1 and overlay.recordings == 1 and overlay.device == owner)
    Swag.require(mainReport[0].status == .Submitted and mainReport[0].serial == previous.serial + 1)
    Swag.require(not renderer.enteredView.state and not renderer.viewBatch.owner.isValid())
    expect extraReport[0].waitForUses(gpu)

    competing.reset()
    discard expect renderer.scheduleViews(ref competing, ref world, extra, extraReport, executor: ref executor)
    expect competing.run()
    Swag.require(extraReport[0].status == .Submitted and extraReport[0].serial == mainReport[0].serial + 1)
    Swag.require(extraReport[0].tickets[graphics].value > mainReport[0].tickets[graphics].value)
    expect mainReport[0].waitForUses(gpu)
    expect extraReport[0].waitForUses(gpu)
}

struct HostAdmissionDevice
{
    using base: DeviceProxy
    armed:      Swag.AtomicValue!{u32}
    entered:    Sync.Event
    resume:     Sync.Event
}

impl IDevice for HostAdmissionDevice
{
    mtd impl features()->DeviceFeatures
    {
        if .armed.exchange(0)
        {
            .entered.signal()
            .resume.wait()
        }

        return .device.features()
    }
}

// A renderer rejects a second host executor while its first batch is still in preflight.
#test
{
    var firstOwner, secondOwner: Swag.Executor
    firstOwner.start()
    defer firstOwner.close()
    secondOwner.start()
    defer secondOwner.close()
    if not firstOwner.isStarted() or not secondOwner.isStarted()
    {
        return
    }

    var device: RecordingDevice
    let backend: IDevice = ref device
    var admission        = HostAdmissionDevice{base: {device: backend}}
    let gpu: IDevice     = ref admission
    admission.entered.init()
    defer admission.entered.release()
    admission.resume.init()
    defer admission.resume.release()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let mainTarget = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(mainTarget)
    let otherTarget = expect gpu.createTarget({width: 20, height: 16})
    defer gpu.destroyTarget(otherTarget)
    let settings = RenderSettings{neutralLighting: true, samples: 1}
    let main:  [1] RenderView = [{view: renderer.createView(), target: mainTarget, settings: settings}]
    let other: [1] RenderView = [{view: renderer.createView(), target: otherTarget, settings: settings}]
    var world: RenderWorld
    var first, competing: TaskGraph
    var mainReport, otherReport: [1] ViewSubmission

    device.holdQueues = true
    expect renderer.renderViews(ref world, other, otherReport)
    let prior = otherReport[0]
    Swag.require(prior.status == .Submitted and not (expect prior.pollReady(gpu)))
    discard expect renderer.scheduleViews(ref first, ref world, main, mainReport, executor: ref firstOwner)
    discard expect renderer.scheduleViews(ref competing, ref world, other, otherReport, executor: ref secondOwner)
    admission.armed.store(1)
    first.start()
    admission.entered.wait()

    // The first batch pauses inside the device feature query. The competing executor
    // can enter independently, so the renderer must already own the admission.
    var refusal: Swag.Error
    catch competing.run() into refusal
    admission.resume.signal()
    expect first.join()
    Swag.require(refusal.value() is Errors.BadParameterError, "a second executor entered during preflight")
    Swag.require(otherReport[0].status == .Submitted and otherReport[0].serial == prior.serial)
    Swag.require(otherReport[0].tickets == prior.tickets)
    Swag.require(mainReport[0].status == .Submitted and mainReport[0].serial == prior.serial + 1)
    Swag.require(not renderer.viewBatch.owner.isValid())

    competing.reset()
    discard expect renderer.scheduleViews(ref competing, ref world, other, otherReport, executor: ref secondOwner)
    expect competing.run()
    Swag.require(otherReport[0].status == .Submitted and otherReport[0].serial == mainReport[0].serial + 1)
    expect prior.waitForUses(gpu)
    expect mainReport[0].waitForUses(gpu)
    expect otherReport[0].waitForUses(gpu)
}

// Empty batches order host jobs and cleanup even when the device executor is stopped.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var world:  RenderWorld
    var stopped: Swag.Executor
    let batches = device.batches.count

    var foreign: TaskGraph
    let outside = foreign.add(func(_) {})
    var graph:   TaskGraph
    var ran     = false
    let inside  = graph.add(func|ref ran|(_) { ran = true })

    requireError(try renderer.scheduleViews(ref graph, ref world, [], predecessors: [inside, inside, outside]),
                 Errors.BadParameterError)
    requireError(try renderer.scheduleViews(ref graph, ref world, [], predecessors: [TaskNode{}]),
                 Errors.BadParameterError)
    Swag.require(graph.count() == 1 and foreign.count() == 1)

    discard expect renderer.scheduleViews(ref graph, ref world, [], predecessors: [inside])
    graph.reset()
    let rebuilt = graph.add(func|ref ran|(_) { ran = true })
    requireError(try renderer.scheduleViews(ref graph, ref world, [], predecessors: [rebuilt, inside, rebuilt]),
                 Errors.BadParameterError)
    Swag.require(graph.count() == 1 and not ran)

    var childRan = false
    let another = graph.addCaller(func|ref childRan|(job)
    {
        discard job.spawnCaller(func|ref childRan|(_) { childRan = true })
    })
    let predecessors = [rebuilt, another, rebuilt, another]
    let completed = expect renderer.scheduleViews(ref graph, ref world, [], predecessors: predecessors, executor: ref stopped)
    Swag.require(graph.count() == 3)
    var inspected = false
    let inspect = graph.addCaller(func|ref ran, ref childRan, ref inspected|(_)
    {
        Swag.require(ran and childRan)
        inspected = true
    })
    graph.precede(completed, inspect)
    expect graph.run()
    Swag.require(inspected and not stopped.isStarted())
    Swag.require(device.batches.count == batches and not renderer.viewBatch.owner.isValid())

    graph.reset()
    ran = false
    let failed = graph.addCaller(func(_) fail { fail HostPhysicsFailure{3} })
    let cancelled = expect renderer.scheduleViews(ref graph, ref world, [], predecessors: [failed], executor: ref stopped)
    let cleanUp = graph.addCaller(func|ref ran|(job)
    {
        Swag.require(job.isCancelled())
        ran = true
    })
    graph.keepOnCancel(cleanUp)
    graph.precede(cancelled, cleanUp)
    requireError(try graph.run(), HostPhysicsFailure)
    Swag.require(ran)
}
