#global private

using Core, Core.Math

// The first on-demand pick needs only its picking pipeline. A later full
// render must still prepare the camera passes it draws.
#test
{
    for visibility in [false, true]
    {
        var device: RecordingDevice
        device.featureSet.primitiveIds = visibility
        let gpu: IDevice = ref device
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        renderer.settings.visibilityBuffer = visibility
        if visibility
        {
            renderer.settings.samples = 1
        }
        let scene = screenCube()
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        // Upload primes the regular front face. A mirrored instance needs a cold variant.
        world.setTransform(world.instanceOf(0), Matrix4x4.createScale({-1, 1, 1}))
        var camera: OrbitCamera
        camera.fit(scene.bounds())

        let before = device.pipelines.count
        discard expect renderer.pickPixel(ref world, camera, 64, 64, 32, 32)
        let picked = device.pipelines.count - before
        Console.printf("on-demand pick created % graphics pipelines\n", picked)
        Swag.require(picked == 1, "the pick prepared a pipeline outside its pass")
        let target = expect gpu.createTarget({width: 64, height: 64})
        defer gpu.destroyTarget(target)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(device.pipelines.count > before + picked)
        Swag.require(renderer.visibilityFrame == visibility)
    }
}

// A deferred pick uses a retained frame's settings only while preparing its own commands.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.samples      = 4
    renderer.settings.balanceLists = true
    let scene = screenCube()
    expect renderer.upload(ref scene)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var retained = RenderedViewFrame{request: {serial: 1, width: 64, height: 64, camera: camera, settings: renderer.settings}}
    retained.request.settings.samples      = 1
    retained.request.settings.balanceLists = false
    var worlds:   ViewWorlds
    var readback: PickReadback
    var view: View
    view.frameSerial = 1
    view.wake.init()
    let serial = view.requestPick(32, 32, 1)
    let request = PickRequest{serial: serial, frame: 1, x: 32, y: 32}

    let empty = pickRenderedFrame(ref view, ref renderer, ref worlds, false, ref retained, request, ref readback)
    Swag.require(empty.available and empty.inBounds and not readback.ticket.isValid())
    Swag.check(renderer.settings.samples == 4 and renderer.settings.balanceLists, "an empty pick changed the active settings")

    worlds.extracted.extract(ref scene)
    let queued = pickRenderedFrame(ref view, ref renderer, ref worlds, false, ref retained, request, ref readback)
    Swag.require(queued.available and queued.inBounds and readback.ticket.isValid())
    Swag.check(renderer.settings.samples == 4 and renderer.settings.balanceLists, "a queued pick changed the active settings")
    expect gpu.wait(readback.ticket)
    gpu.destroyBuffer(readback.buffer)
    readback = {}

    device.submissionQuota = device.batches.count
    let failed = pickRenderedFrame(ref view, ref renderer, ref worlds, false, ref retained, request, ref readback)
    Swag.require(not failed.available and not failed.inBounds and not readback.ticket.isValid())
    Swag.check(renderer.settings.samples == 4 and renderer.settings.balanceLists, "a failed pick changed the active settings")
}

// A refill keeps the original request limit even when the owner cancels and queues more picks.
#test
{
    var view: View
    view.frameSerial = 1
    view.wake.init()
    for _ in 12
    {
        discard view.requestPick(2, 3, 1)
    }

    view.publishPick(1, {frameRequest: 1})
    let through = view.pickSerial
    var requests: [8] PickRequest
    scope
    {
        Sync.scopedLock(ref view.mutex)
        let count = view.collectPendingPicks(0, through, requests)
        Swag.require(count == 8 and requests[0].serial == 2 and requests[7].serial == 9)
    }

    view.cancelPick(9)
    view.cancelPick(10)
    let later = view.requestPick(2, 3, 1)
    Swag.require(later > through and view.picks.count == 12)
    scope
    {
        Sync.scopedLock(ref view.mutex)
        let count = view.collectPendingPicks(9, through, requests)
        Swag.require(count == 2 and requests[0].serial == 11 and requests[1].serial == 12)
    }
}

// Hosts can consume a later result before an earlier request finishes, with a cancelled serial
// between the two. A missing or pending serial preserves the caller's result.
#test
{
    var view: View
    view.frameSerial = 1
    view.wake.init()
    let first = view.requestPick(2, 3, 1)
    let hole  = view.requestPick(4, 5, 1)
    let last  = view.requestPick(6, 7, 1)
    Swag.require(view.cancelPick(hole))
    view.publishPick(last, {frameRequest: 1, width: 23, available: true})

    var result = ViewPick{frameRequest: 9, width: 19}
    Swag.require(not view.takePick(first, ref result) and not view.takePick(hole, ref result))
    Swag.require(result.frameRequest == 9 and result.width == 19)
    Swag.require(view.takePick(last, ref result) and result.frameRequest == 1 and result.width == 23)
    Swag.require(not view.takePick(last, ref result))
    Swag.require(not view.cancelPick(last) and not view.cancelPick(hole) and not view.cancelPick(0))

    view.publishPick(first, {frameRequest: 1, width: 11, available: true})
    Swag.require(view.takePick(first, ref result) and result.frameRequest == 1 and result.width == 11)

    let ready = view.requestPick(7, 8, 1)
    view.publishPick(ready, {frameRequest: 1, width: 32, available: true})
    Swag.require(view.cancelPick(ready))
    Swag.require(not view.takePick(ready, ref result) and not view.cancelPick(ready))
    Swag.require(result.frameRequest == 1 and result.width == 11)
}

private struct TakingPick
{
    view:   *View
    serial: u64
    ready:  Sync.Event
    start:  Sync.Event
    taken:  bool
    result: ViewPick
}

private func takeReadyPick(thread: *const Threading.Thread)
{
    let pick = expect cast(*TakingPick, thread.userParam)
    pick.ready.signal()
    pick.start.wait()
    pick.taken = pick.view.takePick(pick.serial, ref pick.result)
}

// A completed async request has one consumer, even when two host threads race to remove it.
#test
{
    var view: View
    view.frameSerial = 1
    view.wake.init()
    let untouched = view.requestPick(4, 5, 1)
    view.publishPick(untouched, {frameRequest: 1, width: 23, available: true})

    for _ in 32
    {
        let serial = view.requestPick(2, 3, 1)
        view.publishPick(serial, {frameRequest: 1, width: 41, available: true})
        var pick = TakingPick{view: ref view, serial: serial, result: {frameRequest: 9, width: 19}}
        pick.ready.init()
        pick.start.init()
        var caller: Threading.Thread
        expect caller.init(ref takeReadyPick, ref pick)
        expect caller.start()
        let ready = expect pick.ready.waitFor(5_s)
        pick.start.signal()
        let cancelled = view.cancelPick(serial)
        Swag.require(expect caller.waitFor(5_s))
        Swag.require(ready and pick.taken != cancelled)
        if pick.taken
        {
            Swag.check(pick.result.frameRequest == 1 and pick.result.width == 41 and pick.result.available)
        }
        else
        {
            Swag.check(pick.result.frameRequest == 9 and pick.result.width == 19 and not pick.result.available)
        }

        // A late duplicate reply cannot revive a serial after either consumer wins.
        view.publishPick(serial, {frameRequest: 1, width: 51, available: true})
        Swag.check(not view.takePick(serial, ref pick.result) and not view.cancelPick(serial))
    }

    var result: ViewPick
    Swag.check(view.takePick(untouched, ref result) and result.frameRequest == 1 and result.width == 23)
    Swag.check(view.pickSlots.isEmpty() and view.pickResults.isEmpty())
}

// Repeated pick retirement reuses queue and reply slots with requests still outstanding.
#test
{
    var view: View
    view.frameSerial = 1
    view.wake.init()
    var pending: [8] u64
    var replies: [4] u64
    for ref serial in pending
    {
        deref serial = view.requestPick(12, 12, 1)
    }

    for ref serial in replies
    {
        deref serial = view.requestPick(3, 5, 1)
        view.publishPick(deref serial, {frameRequest: 1})
    }

    let pendingCapacity = view.pickSlots.capacity
    let replyCapacity   = view.pickResults.capacity
    for i in 8192
    {
        let pendingIndex = i % pending.count
        let resultIndex  = i % replies.count
        let serial       = pending[pendingIndex]
        view.publishPick(serial, {frameRequest: 1, width: 23, available: true})
        if i % 2
        {
            Swag.require(view.cancelPick(replies[resultIndex]))
        }
        else
        {
            var result: ViewPick
            Swag.require(view.takePick(replies[resultIndex], ref result) and result.frameRequest == 1)
        }

        replies[resultIndex]  = serial
        pending[pendingIndex] = view.requestPick(12, 12, 1)
    }

    Swag.require(view.pickSlots.count == pending.count and view.pickResults.count == replies.count)
    Swag.require(view.pickSlots.capacity == pendingCapacity and view.pickResults.capacity == replyCapacity)
    Swag.require(view.picks.count == pending.count + 1)
}

private struct WaitingPick
{
    view:   *View
    frame:  u64
    result: ViewPick
}

private func waitForViewPick(thread: *const Threading.Thread)
{
    let request = expect cast(*WaitingPick, thread.userParam)
    request.result = request.view.pickFrame(4, 5, request.frame)
}

// Completing a later blocking pick wakes its own caller while the earlier pick
// stays pending. Cancelling the earlier pick also releases its blocked caller.
#test
{
    var view: View
    view.wake.init()
    view.frameSerial = 3
    var first = WaitingPick{view: ref view, frame: 1}
    var second = WaitingPick{view: ref view, frame: 2}
    var earlier, later: Threading.Thread
    expect earlier.init(ref waitForViewPick, ref first)
    expect later.init(ref waitForViewPick, ref second)
    expect earlier.start()
    Threading.waitUntil("the earlier blocking pick is queued", func|ref view|()->bool
    {
        Sync.scopedLock(ref view.mutex)
        return view.pickSlots.count == 1
    })
    expect later.start()
    Threading.waitUntil("both blocking picks are queued", func|ref view|()->bool
    {
        Sync.scopedLock(ref view.mutex)
        return view.pickSlots.count == 2
    })

    var serials: [2] u64
    scope
    {
        Sync.scopedLock(ref view.mutex)
        var pending: [2] PickRequest
        Swag.require(view.collectPendingPicks(0, view.pickSerial, pending) == pending.count)
        for request in pending
        {
            serials[request.frame - 1] = request.serial
        }
    }

    view.publishPick(serials[1], {frameRequest: 2, width: 20, height: 12, available: true, inBounds: true})
    Swag.require(expect later.waitFor(5_s))
    Swag.require(second.result.available and second.result.inBounds and second.result.frameRequest == 2)
    Swag.require(view.cancelPick(serials[0]) and not view.cancelPick(serials[1]))
    Swag.require(expect earlier.waitFor(5_s))
    Swag.require(not first.result.available and first.result.frameRequest == first.frame)
}

// Device loss retires blocking and asynchronous picks against the frames they selected.
#test
{
    var view: View
    view.wake.init()
    view.ready.init()
    view.serial      = 4
    view.frameSerial = 4
    let pendingFrame = view.request({}, 20, 12, {})
    let explicitPick = view.requestPick(4, 5, 1)
    let implicitPick = view.requestPick(4, 5)
    var pick = WaitingPick{view: ref view, frame: 2}
    var caller: Threading.Thread
    expect caller.init(ref waitForViewPick, ref pick)
    expect caller.start()
    Threading.waitUntil("the blocking pick is queued", func|ref view|()->bool
    {
        Sync.scopedLock(ref view.mutex)
        return view.pickSlots.count == 3
    })

    view.failDevice(String.from("device lost"))
    Swag.require(expect caller.waitFor(5_s))
    Swag.check(not pick.result.available and pick.result.frameRequest == 2)
    Swag.check(view.status().completedFrame == pendingFrame)

    // A copy already in flight cannot replace the terminal reply with a hit.
    view.publishPick(explicitPick, {frameRequest: 1, width: 20, height: 12, available: true, inBounds: true, hit: true, originRevision: 41})
    var result: ViewPick
    Swag.check(view.takePick(explicitPick, ref result) and result.frameRequest == 1 and not result.available and not result.originRevision)
    Swag.check(not view.takePick(explicitPick, ref result))

    view.setScene(Scene{})
    Swag.check(view.takePick(implicitPick, ref result) and result.frameRequest == 4 and not result.available)
    let laterPick = view.requestPick(4, 5, 3)
    Swag.check(view.takePick(laterPick, ref result) and result.frameRequest == 3 and not result.available)
    let latestPick = view.requestPick(4, 5)
    Swag.check(view.takePick(latestPick, ref result) and result.frameRequest == pendingFrame and not result.available)
    Swag.check(view.picks.isEmpty() and view.pickSlots.isEmpty() and view.pickResults.isEmpty())
}

// Cancelling a submitted pick leaves its copy on the GPU and skips reading the discarded pixel.
#test
{
    var device: RecordingDevice
    device.holdQueues = true
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let target = expect gpu.createTarget({width: PickTileSize, height: PickTileSize, format: .Rgba32Float})
    defer gpu.destroyTarget(target)
    let buffer = expect gpu.createBuffer({size: PickReadback.Bytes, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(buffer)

    var output: ViewOutput
    var view:   View
    view.wake.init()
    view.frameSerial = 2
    let cancelled = view.requestPick(2, 2, 1)
    let ticket    = expect gpu.copyTargetToBuffer(target, buffer, 0)
    var copy = ViewPickCopy{serial: cancelled, readback: {buffer, ticket},
                            result: {frameRequest: 1, width: 20, height: 12, available: true, inBounds: true}}
    view.cancelPick(cancelled)
    let retained = view.requestPick(2, 2, 2)
    output.publishReadyPick(ref view, ref renderer, ref copy, 0)
    Swag.require(copy.pending() and copy.readback.ticket == ticket and not gpu.isComplete(ticket))
    Swag.require(not device.invalidates and not device.waited)

    device.completeAll()
    output.publishReadyPick(ref view, ref renderer, ref copy, ticket.value)
    Swag.require(not copy.pending() and not device.invalidates, "the cancelled pick must retire without reading its pixel")
    var result = ViewPick{frameRequest: 9, width: 19}
    Swag.require(not view.takePick(cancelled, ref result) and not view.takePick(retained, ref result))
    Swag.require(result.frameRequest == 9 and result.width == 19)

    let next = expect gpu.copyTargetToBuffer(target, buffer, 0)
    copy.readback.ticket = next
    copy.offer(ref view, retained, {frameRequest: 2, width: 32, height: 24, available: true, inBounds: true})
    device.completeAll()
    output.publishReadyPick(ref view, ref renderer, ref copy, next.value)
    Swag.require(view.takePick(retained, ref result) and result.frameRequest == 2 and result.available and result.width == 32)
    Swag.require(device.invalidates == 1 and not device.waited and not copy.pending())

    let oldScene = view.requestPick(2, 2, 2)
    let last = expect gpu.copyTargetToBuffer(target, buffer, 0)
    copy.readback.ticket = last
    copy.offer(ref view, oldScene, {frameRequest: 2, width: 32, height: 24, available: true, inBounds: true})
    view.setScene(Scene{})
    let replacing = unwrap view.scene
    view.scene = null
    Memory.delete(replacing)

    device.completeAll()
    copy.publish(ref view, gpu)
    Swag.require(not copy.pending() and device.invalidates == 1, "an expired scene's completed copy must not read its pixel")
    Swag.require(view.takePick(oldScene, ref result) and not result.available and result.frameRequest == 2)
}

// A request cancelled after staging cannot record or submit a pick tile.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var view: View
    view.wake.init()
    view.frameSerial = 4
    var worlds: ViewWorlds
    let scene = screenCube()
    expect renderer.upload(ref scene)
    worlds.extracted.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var rendered = RenderedViewFrame{request: {serial: 4, width: 16, height: 16, camera: camera,
                                               settings: {neutralLighting: true, samples: 1}}}
    var copy: ViewPickCopy
    defer copy.release(gpu)
    let removed = view.requestPick(2, 2, 4)
    let expired = view.requestPick(2, 2, 4)
    var staged: [2] PickRequest
    scope
    {
        Sync.scopedLock(ref view.mutex)
        Swag.require(view.collectPendingPicks(0, view.pickSerial, staged) == staged.count)
    }

    let batches = device.batches.count
    Swag.require(view.cancelPick(removed) and staged[0].serial == removed)
    let cancelled = pickRenderedFrame(ref view, ref renderer, ref worlds, false, ref rendered, staged[0], ref copy.readback)
    Swag.require(not cancelled.available and not copy.pending() and device.batches.count == batches)
    var result: ViewPick
    Swag.require(not view.takePick(removed, ref result))

    view.setScene(Scene{})
    let replacing = unwrap view.scene
    view.scene = null
    Memory.delete(replacing)
    let obsolete = pickRenderedFrame(ref view, ref renderer, ref worlds, false, ref rendered, staged[1], ref copy.readback)
    Swag.require(not obsolete.available and not copy.pending() and device.batches.count == batches)
    Swag.require(view.takePick(expired, ref result) and not result.available and result.frameRequest == 4)

    view.frameSerial = 5
    rendered.request.serial = 5
    rendered.request.sceneRevision = view.sceneRevision
    let fresh = view.requestPick(2, 2)
    scope
    {
        Sync.scopedLock(ref view.mutex)
        Swag.require(view.collectPendingPicks(0, view.pickSerial, staged) == 1 and staged[0].serial == fresh)
    }

    let accepted = pickRenderedFrame(ref view, ref renderer, ref worlds, false, ref rendered, staged[0], ref copy.readback)
    Swag.require(accepted.available and copy.pending() and device.batches.count > batches)
    copy.offer(ref view, fresh, accepted)
    copy.publish(ref view, gpu)
    Swag.require(view.takePick(fresh, ref result) and result.available and result.frameRequest == 5)
    Swag.require(view.pickSlots.isEmpty())
}

// An owned view can observe terminal device loss with only a pick copy in flight.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var output: ViewOutput
    var view: View
    view.ready.init()
    view.wake.init()
    view.serial      = 4
    view.frameSerial = 4
    view.completedTiming = {11, 12}
    let picked = view.requestPick(2, 2, 3)
    var copy = ViewPickCopy{serial: picked, readback: {ticket: {.Graphics, 1}},
                            result: {frameRequest: 3, width: 20, height: 12, available: true, inBounds: true, originRevision: 41}}
    Swag.require(not view.status().deviceLost)
    output.published.notifier.indicateFailure(.VK_ERROR_DEVICE_LOST)
    output.publishReadyPick(ref view, ref renderer, ref copy, 1)

    let terminal = view.status()
    Swag.require(terminal.deviceLost and terminal.failure.contains("wait for a pick copy"),
                 "a lost pick wait did not retire the device")
    Swag.require(terminal.completedFrame == 4 and terminal.completedTiming.requestedAt == 11 and terminal.completedTiming.publishedAt == 12)
    var result: ViewPick
    Swag.require(view.takePick(picked, ref result) and result.frameRequest == 3 and not result.available and not result.originRevision)
    Swag.require(not copy.pending() and not device.waited)
    let later = view.request({}, 20, 12, {})
    Swag.require(view.status().deviceLost and view.status().completedFrame == later and not view.hasRequest())
}

// A cached snapshot, a late frame, and a queued pick can all outlive a scene replacement.
#test
{
    var view: View
    view.wake.init()
    view.ready.init()
    var output: ViewOutput
    let publisher = ref output.published
    let record    = ref publisher.current
    record.request.serial = 1
    publisher.publish(ref view, record)
    let pending = view.requestPick(2, 2, 1)

    record.request.serial = 2
    record.picking        = {width: 4, height: 4}
    publisher.publish(ref view, record)
    Swag.require(view.pick(4, 4, 2).available)
    let cached = view.requestPick(4, 4)

    var next: Scene
    view.setScene(#move next)
    let unavailable = view.requestPick(2, 2, 1)
    var stale: ViewPick
    Swag.check(view.takePick(unavailable, ref stale) and not stale.available and stale.frameRequest == 1)
    Swag.check(not view.pick(4, 4, 2).available, "the old cached snapshot survived scene replacement")
    Swag.check(view.takePickingFrame(2).size().width == 0, "the old picking buffer could still be taken")

    record.request.serial = 3
    record.picking        = {width: 4, height: 4}
    publisher.publish(ref view, record)
    Swag.check(not view.pick(4, 4, 3).available, "an old frame published its picking snapshot after scene replacement")
    Swag.check(view.takePick(cached, ref stale) and not stale.available and stale.frameRequest == 2,
               "a cached pick must expire with the frame it selected")
    Swag.check(not view.takePick(cached, ref stale), "taking the expired pick did not consume it")

    view.publishPick(pending, {frameRequest: 1, width: 4, height: 4, available: true, inBounds: true})
    var result: ViewPick
    let completed = view.takePick(pending, ref result)
    Swag.check(completed and not result.available and result.frameRequest == 1,
               "a late pick must expire with the frame it selected")
    Swag.check(not publisher.findPickFrame({frame: 1, sceneRevision: view.sceneRevision}))
    Swag.check(not publisher.findPickFrame({frame: 3, sceneRevision: view.sceneRevision}))

    record.request = {serial: 4, sceneRevision: view.sceneRevision}
    record.picking = {width: 4, height: 4}
    publisher.publish(ref view, record)
    Swag.require(view.pick(4, 4, 4).available)
    Swag.require(publisher.findPickFrame({frame: 4, sceneRevision: view.sceneRevision}) != null)
}
