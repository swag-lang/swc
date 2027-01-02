#global private

using Core

struct UnrenderableHostOverlay {}

impl IRenderOverlay for UnrenderableHostOverlay
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, _: *OverlayGraph) fail
    {
        fail Errors.BadParameterError{"host overlay rejected the frame"}
    }

    mtd impl release(_: IDevice) {}
}

// A host device observes the accepted request, its submitted target and a later terminal failure.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:    IDevice = device
    var broken: UnrenderableHostOverlay
    let view = expect View.openBorrowed(device)
    defer View.close(view)
    view.setProfiling(false)
    view.setRenderSettings(cpuRenderSettings())

    var scene = screenCube()
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    let replaced = view.request(camera, 24, 16, {0, 0, 0, 1})
    let postedAt = Time.monotonicTicks()
    let wanted   = view.request(camera, 32, 24, {0, 0, 0, 1})
    let pending  = view.status()
    Swag.require(wanted == replaced + 1 and pending.requestedFrame == wanted and pending.completedFrame == 0)
    Swag.require(pending.pendingFrame == wanted and not pending.borrowedFrameOffers and not pending.heldBorrowedFrames)
    Swag.require(pending.replacedRequests == 1 and pending.lastReplacedFrame == replaced)

    let previous = device.graphicsTicket()
    Swag.require(expect view.drawBorrowedRequest(), view.frameFailure())
    let submitted = device.graphicsTicket()
    let completed = view.status()
    Swag.require(completed.completedFrame == wanted and completed.failure.isEmpty() and not completed.completedOriginRevision)
    Swag.require(not completed.pendingFrame and completed.borrowedFrameOffers == 1 and not completed.heldBorrowedFrames)
    Swag.require(completed.completedTiming.requestedAt >= postedAt and
                 completed.completedTiming.publishedAt >= completed.completedTiming.requestedAt)
    Swag.require(completed.resolution.outputWidth == 32 and completed.resolution.outputHeight == 24)
    Swag.require(submitted.value > previous.value)

    var copiedSerial = Swag.U64.Max
    Swag.require(view.takeFrame(ref copiedSerial).pixels.isEmpty() and copiedSerial == 0)
    expect gpu.wait(submitted)
    Swag.require(not (expect view.drawBorrowedRequest()))
    let presented = view.takeBorrowedFrame()
    Swag.require(presented.lease.isValid() and
                 presented.serial == wanted and
                 presented.ready.value == submitted.value)
    defer Swag.require(view.releaseBorrowedFrame(presented.lease))
    let beforePresentation = Time.monotonicTicks()
    view.setPresentedFrame(presented.serial)
    let presentation = view.status()
    Swag.require(presentation.presentedFrame == wanted and
                 presentation.presentedAt >= beforePresentation and presentation.presentedAt <= Time.monotonicTicks())
    Swag.require(presentation.presentedAt >= presentation.completedTiming.publishedAt)
    Swag.require(not view.takeBorrowedFrame().lease.isValid())

    let overlays: [1] IRenderOverlay = [ref broken]
    view.setOverlays(overlays)
    let failed = view.request(camera, 32, 24, {0, 0, 0, 1})
    Swag.require(not (expect view.drawBorrowedRequest()))
    let terminal = view.status()
    Swag.require(terminal.requestedFrame == failed and terminal.completedFrame == failed)
    Swag.require(terminal.failure.contains("host overlay rejected the frame") and not terminal.deviceLost)
    Swag.require(terminal.replacedRequests == 1 and terminal.lastReplacedFrame == replaced)
    Swag.require(terminal.completedTiming.requestedAt >= completed.completedTiming.publishedAt and
                 terminal.completedTiming.publishedAt >= terminal.completedTiming.requestedAt)
    Swag.require(terminal.presentedFrame == presented.serial and terminal.presentedAt == presentation.presentedAt)
    view.setPresentedFrame(presented.serial)
    Swag.require(view.status().presentedAt == presentation.presentedAt)
    view.setPresentedFrame(0)
    let released = view.status()
    Swag.require(not released.presentedFrame and not released.presentedAt and released.completedFrame == failed)
    copiedSerial = Swag.U64.Max
    Swag.require(view.takeFrame(ref copiedSerial).pixels.isEmpty() and copiedSerial == 0)
    Swag.require(not view.takeBorrowedFrame().lease.isValid())

    expect gpu.wait(device.graphicsTicket())
    Swag.require(not (expect view.drawBorrowedRequest()) and view.status().completedFrame == failed)
}

// The presenter can skip several fully rendered borrowed offers in one poll.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let view = expect View.openBorrowed(device)
    defer View.close(view)
    view.setProfiling(false)
    view.setRenderSettings(cpuRenderSettings())

    var scene = screenCube()
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    var serial: u64
    for _ in ViewTargetExchange.Slots
    {
        serial = view.request(camera, 32, 24, {0, 0, 0, 1})
        Swag.require(expect view.drawBorrowedRequest(), view.frameFailure())
        expect gpu.wait(device.graphicsTicket())
    }

    Swag.require(not (expect view.drawBorrowedRequest()))
    let pending = view.status()
    Swag.require(pending.completedFrame == serial and not pending.skippedBorrowedFrames)
    Swag.require(pending.borrowedFrameOffers == ViewTargetExchange.Slots and not pending.heldBorrowedFrames)
    let shown = view.takeBorrowedFrame()
    Swag.require(shown.lease.isValid() and shown.serial == serial)
    defer Swag.require(view.releaseBorrowedFrame(shown.lease))
    let retired = view.status()
    Swag.require(retired.skippedBorrowedFrames == ViewTargetExchange.Slots - 1 and
                 retired.lastSkippedBorrowedFrame == shown.serial - 1)
    Swag.require(not retired.borrowedFrameOffers and retired.heldBorrowedFrames == 1)
    Swag.require(not retired.replacedRequests and not retired.skippedReadbacks and not retired.replacedUnreadFrames)
    Swag.require(not view.takeBorrowedFrame().lease.isValid())
    Swag.require(view.status().skippedBorrowedFrames == retired.skippedBorrowedFrames)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// A pick queued for the displayed frame stays attached to it as two newer requests coalesce.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:     IDevice = device
    var handoff: WorldHandoff
    let view = expect View.openBorrowed(device)
    defer View.close(view)
    view.setProfiling(false)
    view.setRenderSettings(cpuRenderSettings())

    var scene = screenCube()
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var source: RenderWorld
    source.extract(ref scene)
    let instance = source.instanceOf(0)
    view.setScene(#move scene)
    view.attachWorld(ref handoff)
    Swag.require(handoff.publishFrame(ref source, [], 0, originRevision: 41))

    let first = view.request(camera, 48, 36, {0, 0, 0, 1})
    Swag.require(expect view.drawBorrowedRequest(), view.frameFailure())
    source.setTransform(instance, Core.Math.Matrix4x4.createTranslation({10, 0, 0}))
    Swag.require(handoff.publishFrame(ref source, [], 2, originRevision: 42))
    expect gpu.wait(device.graphicsTicket())
    Swag.require(not (expect view.drawBorrowedRequest()))
    let shown = view.takeBorrowedFrame()
    Swag.require(shown.lease.isValid() and shown.serial == first and shown.originRevision == 41)
    Swag.require(shown.simulationTick.known and shown.simulationTick.value == 0)
    defer Swag.require(view.releaseBorrowedFrame(shown.lease))
    view.setPresentedFrame(shown.serial)

    let discarded = view.request(camera, 40, 30, {0, 0, 0, 1})
    let latest    = view.request(camera, 32, 24, {0, 0, 0, 1})
    let retained  = view.requestPick(24, 18, shown.serial)
    let missing   = view.requestPick(20, 15, discarded)

    var result: ViewPick
    Swag.require(not view.takePick(retained, ref result))
    Swag.require(expect view.drawBorrowedRequest(), view.frameFailure())
    Swag.require(view.status().completedFrame == latest and not view.takePick(retained, ref result))
    expect gpu.wait(device.graphicsTicket())
    Swag.require(not (expect view.drawBorrowedRequest()))

    Swag.require(view.takePick(retained, ref result))
    Swag.require(result.frameRequest == shown.serial and result.originRevision == shown.originRevision)
    Swag.require(result.width == 48 and result.height == 36)
    Swag.require(result.available and result.inBounds and result.hit and result.surface.instance == instance)
    Swag.require(source.resolveInstance(result.surface.reference) == instance)
    Swag.require(not view.takePick(retained, ref result))
    Swag.require(view.takePick(missing, ref result) and result.frameRequest == discarded and
                 not result.available and not result.hit and result.originRevision == 0)

    let next = view.takeBorrowedFrame()
    Swag.require(next.lease.isValid() and next.serial == latest and next.originRevision == 42)
    Swag.require(next.simulationTick.known and next.simulationTick.value == 2)
    defer Swag.require(view.releaseBorrowedFrame(next.lease))

    let beforeCancel = device.graphicsTicket()
    let cancelled    = view.requestPick(24, 18, shown.serial)
    Swag.require(not (expect view.drawBorrowedRequest()))
    let cancelledCopy = device.graphicsTicket()
    Swag.require(cancelledCopy.value > beforeCancel.value and not view.takePick(cancelled, ref result))
    Swag.require(view.cancelPick(cancelled) and not view.cancelPick(cancelled))
    let retried = view.requestPick(24, 18, shown.serial)
    result = {frameRequest: discarded, width: 40}
    expect gpu.wait(cancelledCopy)
    Swag.require(not (expect view.drawBorrowedRequest()))
    Swag.require(device.graphicsTicket().value > cancelledCopy.value)
    Swag.require(not view.takePick(cancelled, ref result) and not view.takePick(retried, ref result))
    Swag.require(result.frameRequest == discarded and result.width == 40)
    expect gpu.wait(device.graphicsTicket())
    Swag.require(not (expect view.drawBorrowedRequest()))
    Swag.require(view.takePick(retried, ref result) and result.frameRequest == shown.serial and result.hit)

    let current = view.requestPick(16, 12, next.serial)
    Swag.require(not (expect view.drawBorrowedRequest()))
    expect gpu.wait(device.graphicsTicket())
    Swag.require(not (expect view.drawBorrowedRequest()))
    Swag.require(view.takePick(current, ref result) and result.frameRequest == latest)
    Swag.require(result.available and result.inBounds and not result.hit and result.originRevision == next.originRevision)

    let captured = view.request(camera, 32, 24, {0, 0, 0, 1}, picking: true)
    Swag.require(expect view.drawBorrowedRequest(), view.frameFailure())
    let replayed = view.status()
    Swag.require(replayed.completedFrame == captured and
                 replayed.completedSimulationTick.known and
                 replayed.completedSimulationTick.value == 2)
    let snapshot = view.takePickingFrame(captured)
    let sample = snapshot.sample(16, 12, captured, captured)
    Swag.require(sample.available and sample.originRevision == 42)
    Swag.require(snapshot.sample(16, 12, captured, first).originRevision == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

func takeHostFrame(view: *View, device: *VulkanDevice, serial: u64)->BorrowedViewFrame
{
    let gpu: IDevice = device
    Swag.require(expect view.drawBorrowedRequest(), view.frameFailure())
    expect gpu.wait(device.graphicsTicket())
    Swag.require(not (expect view.drawBorrowedRequest()))
    let frame = view.takeBorrowedFrame()
    Swag.require(frame.lease.isValid() and frame.serial == serial)
    return frame
}

// Fast and slow views consume independent queues from the same simulation world.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    var fastHandoff, slowHandoff: WorldHandoff
    let fast = expect View.openBorrowed(device)
    defer View.close(fast)
    let slow = expect View.openBorrowed(device)
    defer View.close(slow)

    var scene = screenCube()
    var source: RenderWorld
    source.extract(ref scene)
    let instance = source.instanceOf(0)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    for view in [fast, slow]
    {
        view.setProfiling(false)
        view.setRenderSettings(cpuRenderSettings())
    }

    fast.setScene(#move scene)
    slow.setScene(screenCube())
    fast.attachWorld(ref fastHandoff)
    slow.attachWorld(ref slowHandoff)

    Swag.require(slowHandoff.publishFrame(ref source, [], 0, originRevision: 40))
    let held = takeHostFrame(slow, device, slow.request(camera, 24, 16, {0, 0, 0, 1}))
    defer Swag.require(slow.releaseBorrowedFrame(held.lease))
    slow.setPresentedFrame(held.serial)

    for tick in 1_u64 until 4
    {
        source.setTransform(instance, Core.Math.Matrix4x4.createTranslation({cast(f32, tick), 0, 0}))
        Swag.require(fastHandoff.publishFrame(ref source, [], tick, originRevision: 40 + tick))
        let accepted = slowHandoff.publishFrame(ref source, [], tick, originRevision: 40 + tick)
        Swag.require(accepted == (tick < 3))
        let frame = takeHostFrame(fast, device, fast.request(camera, 32, 24, {0, 0, 0, 1}))
        Swag.require(frame.originRevision == 40 + tick and frame.simulationTick.known and frame.simulationTick.value == tick)
        Swag.require(fast.releaseBorrowedFrame(frame.lease))
    }

    let lagged = takeHostFrame(slow, device, slow.request(camera, 24, 16, {0, 0, 0, 1}))
    Swag.require(lagged.originRevision == 42 and lagged.simulationTick.known and lagged.simulationTick.value == 2)
    Swag.require(slow.releaseBorrowedFrame(lagged.lease))
    let laggedStatus = slow.status()
    Swag.require(laggedStatus.completedFrame == lagged.serial and laggedStatus.completedOriginRevision == 42)
    Swag.require(laggedStatus.completedSimulationTick.known and laggedStatus.completedSimulationTick.value == 2)
    Swag.require(laggedStatus.presentedFrame == held.serial)
    Swag.require(fast.status().completedOriginRevision == 43 and fast.status().worldHandoffs == 3)
    Swag.require(laggedStatus.worldHandoffs == 3)

    Swag.require(slowHandoff.publishFrame(ref source, [], 3, originRevision: 43))
    let caughtUp = takeHostFrame(slow, device, slow.request(camera, 24, 16, {0, 0, 0, 1}))
    Swag.require(caughtUp.originRevision == 43 and caughtUp.simulationTick.known and caughtUp.simulationTick.value == 3)
    Swag.require(held.originRevision == 40 and held.simulationTick.known and held.simulationTick.value == 0)
    Swag.require(slow.releaseBorrowedFrame(caughtUp.lease) and slow.status().worldHandoffs == 4)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// A full presenter can stop the view past a scene change and resize until it returns a slot.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const CopyStride = 16_384_u64
    let readback = expect gpu.createBuffer({size: 4 * CopyStride, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    var lastUse: SubmitTicket
    scope
    {
        let view = expect View.openBorrowed(device)
        defer View.close(view)
        view.setProfiling(false)
        view.setRenderSettings(cpuRenderSettings())
        var scene = screenCube()
        var camera: OrbitCamera
        camera.fit(scene.bounds())
        view.setScene(#move scene)

        var held: [3] BorrowedViewFrame
        defer for frame in held where frame.lease.isValid()
        {
            Swag.require(view.releaseBorrowedFrame(frame.lease))
        }

        for ref frame, index in held
        {
            let request = view.request(camera, 32, 24, {0, 0, 0, 1})
            deref frame = takeHostFrame(view, device, request)
            if index
            {
                Swag.require(frame.ready.value > held[index - 1].ready.value)
            }
        }

        let beforeCopy = device.graphicsTicket()
        let submitted  = view.requestPick(16, 12, held[2].serial)
        Swag.require(not (expect view.drawBorrowedRequest()))
        let pickCopy = device.graphicsTicket()
        var result: ViewPick
        Swag.require(pickCopy.value > beforeCopy.value and not view.takePick(submitted, ref result))
        let queued = view.requestPick(16, 12, held[1].serial)
        view.setScene(Scene{})
        expect gpu.wait(pickCopy)

        let discarded = view.request(camera, 40, 30, {0, 0, 0, 1})
        let resized   = view.request(camera, 48, 32, {0, 0, 0, 1})
        let before = device.graphicsTicket()
        Swag.require(not (expect view.drawBorrowedRequest()))
        let blocked = view.status()
        Swag.require(blocked.requestedFrame == resized and blocked.completedFrame == held[2].serial)
        Swag.require(blocked.replacedRequests == 1 and blocked.lastReplacedFrame == discarded)
        Swag.require(blocked.failure.isEmpty() and device.graphicsTicket() == before and not view.takeBorrowedFrame().lease.isValid())
        Swag.require(view.takePick(submitted, ref result) and not result.available and result.frameRequest == held[2].serial)
        Swag.require(view.takePick(queued, ref result) and not result.available and result.frameRequest == held[1].serial)

        let middle = held[1]
        let copied = expect gpu.copyTargetToBuffer(middle.target, readback, 0)
        Swag.require(copied.value > before.value and view.releaseBorrowedFrame(middle.lease, copied))
        held[1] = {}
        expect gpu.wait(copied)
        held[1] = takeHostFrame(view, device, resized)
        let replacement = held[1]
        Swag.require(replacement.serial > discarded and replacement.lease.slot == middle.lease.slot)
        Swag.require(replacement.lease.generation != middle.lease.generation and not view.releaseBorrowedFrame(middle.lease))
        Swag.require((expect gpu.targetDesc(replacement.target)).width == 48)
        Swag.require((expect gpu.targetDesc(held[0].target)).width == 32 and (expect gpu.targetDesc(held[2].target)).width == 32)

        // The presenter can still use both older targets after the new scene and resize.
        for frame, index in held
        {
            lastUse = expect gpu.copyTargetToBuffer(frame.target, readback, (index + 1) * CopyStride)
            Swag.require(lastUse.value > frame.ready.value)
        }

        for index in [1, 2, 0]
        {
            Swag.require(view.releaseBorrowedFrame(held[index].lease, lastUse))
            held[index] = {}
        }
    }

    Swag.require(gpu.isComplete(lastUse))
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// An owned view drains unavailable picks ahead of a valid pick without a new frame request.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var scene = screenCube()
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var world: RenderWorld
    world.extract(ref scene)
    world.originRevision = 41
    var handoff: WorldHandoff
    Swag.require(handoff.publishFrame(ref world, [], 0))
    let view = expect View.open(shaderFallbacks: false)
    defer View.close(view)
    view.setRenderSettings(cpuRenderSettings())
    view.setScene(#move scene)
    view.attachWorld(ref handoff)
    discard expect view.snapshot.start(ref view.hud, 0)
    Threading.waitUntil("publication capture armed", func|view|()->bool => view.profileStatus().phase == .Recording)
    let shown = view.request(camera, 32, 24, {0, 0, 0, 1})
    Threading.waitUntil("the owned view publishes its frame", func|view, shown|()->bool
    {
        return view.status().completedFrame == shown
    })

    let shownStatus = view.status()
    Swag.require(shownStatus.failure.isEmpty() and shownStatus.completedOriginRevision == 41)
    Swag.require(shownStatus.completedSimulationTick.known and shownStatus.completedSimulationTick.value == 0)
    var expired: [12] u64
    for ref serial in expired
    {
        deref serial = view.requestPick(16, 12, shown + 1)
    }

    let retained = view.requestPick(16, 12, shown)
    for serial in expired
    {
        var result: ViewPick
        Threading.waitUntil("the unavailable pick retires", func|view, serial, ref result|()->bool
        {
            return view.takePick(serial, ref result)
        })

        Swag.require(not result.available and result.frameRequest == shown + 1)
    }

    var hit: ViewPick
    Threading.waitUntil("the retained pick retires after the unavailable requests", func|view, retained, ref hit|()->bool
    {
        return view.takePick(retained, ref hit)
    })

    Swag.require(hit.available and hit.hit and hit.frameRequest == shown and hit.originRevision == 41)
    Swag.require(view.status().completedFrame == shown and not view.status().replacedUnreadFrames)

    world.originRevision = 42
    Swag.require(handoff.publish(ref world))
    let next = view.request(camera, 32, 24, {0, 0, 0, 1})
    Threading.waitUntil("the owned view replaces the unread image", func|view, next|()->bool
                        => view.status().completedFrame == next)
    let status = view.status()
    Swag.require(status.failure.isEmpty() and status.replacedUnreadFrames == 1 and status.lastReplacedUnreadFrame == shown)
    Swag.require(status.completedFrame == next and status.completedOriginRevision == 42 and
                 not status.completedSimulationTick.known)
    var taken, origin: u64
    var tick = shownStatus.completedSimulationTick
    Swag.require(view.takeFrame(ref taken, ref origin, ref tick).width == 32 and taken == next and origin == 42)
    Swag.require(not tick.known)
    Swag.require(view.takeFrame(ref taken, ref origin).pixels.isEmpty() and not taken and not origin)
    view.setPresentedFrame(next)
    Threading.waitUntil("both owned publications were recorded", func|view|()->bool
    {
        Sync.scopedLock(ref view.snapshot.mutex)
        return view.snapshot.publications.count == 2
    })
    discard view.snapshot.stop()
    view.snapshot.wait()
    let capture  = view.profileStatus()
    Swag.require(capture.phase == .Complete, capture.error)
    let metadata = expect File.readAllText(Path.combine(capture.directory, "capture.json"))
    let timeline = expect File.readAllText(capture.timeline)
    Swag.require(Utf8.contains(metadata, "\"publication_events\":2,\"overwritten_publication_events\":0"))
    Swag.require(Utf8.contains(metadata, "\"presentation_events\":1"))
    Swag.require(Utf8.contains(metadata, "\"take_events\":1,\"overwritten_take_events\":0"))
    Swag.require(Utf8.contains(timeline, "\"cat\":\"publication\",\"ph\":\"I\""))
    Swag.require(Utf8.contains(timeline, "\"cat\":\"take\",\"ph\":\"I\""))
}
