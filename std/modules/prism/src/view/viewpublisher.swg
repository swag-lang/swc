#global public

using Core, Core.Math

// What one frame of a [[Prism.View]] publishes.
private struct ViewFrameRecord
{
    request:          FrameRequest
    players:          Array!{AnimationPlayer}
    frame:            Pixel.Image
    picking:          PickingBuffer
    mirrored:         bool
    pickRegion:       ViewPickRegion
    failure:          String
    drawnMeshRegions: u32
    resolution:       ViewResolution
    worldHandoffs:    u64
    stats:            FrameStats
    hasStats:         bool
}

// Owns one queued pick copy and the metadata to publish when it retires.
internal struct ViewPickCopy
{
    readback: PickReadback
    serial:   u64
    result:   ViewPick
}

internal impl ViewPickCopy
{
    mtd const pending()->bool => .readback.ticket.isValid()

    mtd offer(view: *View, serial: u64, result: ViewPick)
    {
        if .pending()
        {
            .serial = serial
            .result = result
        }
        else
        {
            view.publishPick(serial, result)
        }
    }

    mtd cancel()
    {
        .result.available = false
        .result.inBounds  = false
        .result.originRevision = 0
    }

    mtd publish(view: *View, device: IDevice)
    {
        if .result.available and not view.admitPendingPick(.serial)
        {
            .readback.ticket = {}
            return
        }

        defer
        {
            .readback.ticket = {}
            view.publishPick(.serial, .result)
        }

        if .result.available
        {
            .result.surface = catch .readback.read(device)
            {
                .cancel()
                return
            }

            .result.hit = .result.surface.isValid()
        }
    }

    mtd release(device: IDevice)
    {
        catch device.wait(.readback.ticket)
        device.destroyBuffer(.readback.buffer)
        .readback.ticket = {}
        .readback.buffer = {}
    }
}

#assert(TargetReadback.Slots < Gpu.VulkanFrameNotifier.MaxSlots)

// What the thread of a [[Prism.View]] publishes after each frame, and the frames it keeps for
// picks.
//
// The view reserves a copy slot before rendering. The device owner checks submitted copies
// without waiting and publishes the newest completed image with its corresponding frame record.
#[Swag.NoCopy]
private struct ViewPublisher
{
    recent:   [3] RenderedViewFrame
    latest:   u32
    frames:   [TargetReadback.Slots] ViewFrameRecord
    current:  ViewFrameRecord
    first:    u32     // Oldest submitted copy that has not been consumed.
    reserved: s32     // Atomic. From render admission to consumption of the copy.
    readback: TargetReadback
    notifier: Gpu.VulkanFrameNotifier
}

internal impl ViewPublisher
{
    mtd hasReadbackRoom()->bool => Swag.atomicLoad(ref .reserved) < cast(s32, TargetReadback.Slots)

    mtd reserveReadback()
    {
        Swag.assert(.hasReadbackRoom(), "a frame needs a free readback slot")
        discard Swag.atomicAdd(ref .reserved, 1)
    }

    mtd releaseReadbacks(view: *View, count: s32)
    {
        let reserved = Swag.atomicAdd(ref .reserved, -count)
        Swag.assert(reserved >= count, "cannot release unreserved readback slots")
        if reserved == cast(s32, TargetReadback.Slots) and view.hasRequest()
        {
            view.wake.signal()
        }
    }

    // Suppresses results from an old scene while leaving their buffers reserved until ready.
    mtd forgetReadbacks()
    {
        for ref record in .frames
        {
            record.request.serial = 0
        }
    }

    // Suppresses the results already published for the requests of an old scene.
    mtd forgetRecent()
    {
        for ref rendered in .recent
        {
            rendered.request.serial = 0
        }
    }

    // Copies the captured frame into a reserved buffer. A failed copy publishes the failure.
    mtd startReadback(view: *View, device: IDevice, target: TargetHandle)
    {
        if view.deviceFailed.isRaised()
        {
            .releaseReadbacks(view, 1)
            return
        }

        catch
        {
            try .notifier.check("wait for frame copy")
            let slot = try .readback.begin(device, target)
            swap(ref .current, ref .frames[slot])
            .notifier.watch(slot, .readback.slots[slot].ticket)
        } as error
        {
            .publishReadbackFailure(view, ref .current, error)
            .releaseReadbacks(view, 1)
        }
    }

    // Reclaims the completed prefix of the copy ring and maps only its newest image.
    mtd publishReady(view: *View, device: IDevice, profiler: *FrameProfiler)
    {
        const Slots = TargetReadback.Slots
        var ready: u32
        for offset in Slots
        {
            let slot = (.first + offset) % Slots
            if not .readback.isPending(slot)
            {
                break
            }

            catch
            {
                try .notifier.check("wait for frame copy")
                if not try .readback.isReady(device, slot)
                {
                    break
                }
            } as error
            {
                .failReadbacks(view, device, error)
                return
            }

            ready += 1
        }

        if not ready
        {
            return
        }

        defer .releaseReadbacks(view, cast(s32, ready))
        var skipped, lastSkipped: u64
        for offset in ready - 1
        {
            let slot = (.first + cast(u32, offset)) % Slots
            let serial = .frames[slot].request.serial
            if serial
            {
                skipped += 1
                lastSkipped = serial
            }

            .readback.skip(slot)
        }

        if skipped
        {
            Sync.scopedLock(ref view.mutex)
            view.skippedReadbacks += skipped
            view.lastSkippedReadbackFrame = lastSkipped
        }

        let last = (.first + ready - 1) % Slots
        .first = (.first + ready) % Slots
        let latest = ref .frames[last]
        if not latest.request.serial or not latest.failure.isEmpty()
        {
            .readback.skip(last)
        }
        else
        {
            let reading = profiler.beginJob("copy readback pixels")
            catch
            {
                defer profiler.endJob(reading)
                latest.frame = try .readback.read(device, last)
            } as error
            {
                .publishReadbackFailure(view, latest, error)
                return
            }
        }

        // A ready readback can also retire the profiler's last frame, even when no new render follows.
        profiler.collect(device)
        .publish(view, latest, measured: profiler.hasFrameStats() ? profiler.frameStats() : null)
    }

    private mtd failReadbacks(view: *View, device: IDevice, error: any)
    {
        var failed: s32
        for slot in TargetReadback.Slots where .readback.isPending(cast(u32, slot))
        {
            failed += 1
        }

        let last   = (.readback.next + TargetReadback.Slots - 1) % TargetReadback.Slots
        let record = ref .frames[last]
        .readback.release(device)
        .first = 0
        .publishReadbackFailure(view, record, error)
        .releaseReadbacks(view, failed)
    }

    private mtd publishReadbackFailure(view: *View, record: *ViewFrameRecord, error: any)
    {
        record.failure = Format.toString("cannot render the scene: %", Errors.message(error))
        record.drawnMeshRegions = 0
        .publish(view, record, Gpu.isDeviceLoss(error))
    }

    // Finds the retained frame of a pick in the scene revision the caller requested.
    mtd const findPickFrame(pick: PickRequest)->maybe *const RenderedViewFrame
        where result from me
    {
        for ref rendered in .recent where rendered.request.serial == pick.frame and
                                          rendered.request.sceneRevision == pick.sceneRevision
        {
            return rendered
        }

        return null
    }

    // Hands the frame of `record` to the owner of `view`, and keeps its request and pose for picks.
    mtd publish(view: *View, record: *ViewFrameRecord, deviceLost = false, measured: maybe *const FrameStats = null)
    {
        var retired: ProfileRequestRetirement
        var publishedRequest, publishedAt: u64
        defer
        {
            if retired.request
            {
                view.snapshot.recordRequestRetirement(.DeviceLoss, retired)
            }

            if publishedAt
            {
                view.snapshot.recordPublication(publishedRequest, publishedAt)
            }
        }

        Sync.scopedLock(ref view.mutex)
        var terminal: String
        if deviceLost
        {
            terminal = record.failure
        }

        defer
        {
            if deviceLost
            {
                retired = view.retireDeviceFailure(#move terminal, record.request.serial)
            }
        }

        if record.request.serial <= view.frameSerial
        {
            return
        }

        let currentScene = record.request.sceneRevision == view.sceneRevision
        if currentScene and record.failure.isEmpty()
        {
            // Keep the presented pose and the two newest submissions independently.
            var oldest = Swag.U64.Max
            for ref rendered, index in .recent
            {
                let serial = rendered.request.serial
                if serial < oldest and (not serial or serial != view.presentedFrame)
                {
                    .latest = cast(u32, index)
                    oldest  = serial
                }
            }

            let rendered = ref .recent[.latest]
            rendered.request    = record.request
            rendered.mirrored   = record.mirrored
            rendered.pickRegion = record.pickRegion
            rendered.players.clear()
            rendered.players.add(record.players.toSlice())
        }

        if view.framePending
        {
            view.replacedUnreadFrames += 1
            view.lastReplacedUnreadFrame = view.frameSerial
        }

        view.frame            = #move record.frame
        view.picking          = currentScene ? #move record.picking : PickingBuffer{}
        view.frameSerial      = record.request.serial
        view.completedTiming  = record.request.requestedAt ? {record.request.requestedAt, Time.monotonicTicks()} : {}
        view.completedOriginRevision = record.request.originRevision
        view.completedSimulationTick = record.request.simulationTick
        view.framePending     = not view.frame.pixels.isEmpty()
        view.failure          = #move record.failure
        view.drawnMeshRegions = record.drawnMeshRegions
        view.resolution       = record.resolution
        view.worldHandoffs    = record.worldHandoffs
        if view.framePending and view.failure.isEmpty() and view.snapshot.isRecording()
        {
            publishedRequest = view.frameSerial
            publishedAt      = view.completedTiming.publishedAt
        }

        if let stats = measured where stats.frameRequest <= view.frameSerial
        {
            view.updateFrameStats(stats)
        }
        else if record.hasStats
        {
            view.updateFrameStats(ref record.stats)
        }

        if not deviceLost
        {
            view.ready.signal()
        }
    }
}

// A frame of a [[Prism.View]] rendered and not yet completed: what it publishes once complete.
private struct ViewPendingFrame
{
    request:       FrameRequest
    players:       Array!{AnimationPlayer}
    picking:       PickingBuffer
    mirrored:      bool
    pickRegion:    ViewPickRegion
    worldHandoffs: u64
    target:        TargetHandle     // Target read back once complete.
    readback:      bool             // Whether the frame is read back from `target`.
}

// What the thread of a [[Prism.View]] keeps from frame to frame to complete them and hand them to
// the device thread, which publishes them.
//
// The view's thread holds each frame before it renders it. A frame drawn into the view's own
// target completes while the next frame prepares, and the frames complete in the order they were
// held.
#[Swag.NoCopy]
internal struct ViewOutput
{
    published:        ViewPublisher
    presenting:       Swag.Work     // The device thread's work of the frame completed last.
    hudState:         ViewHudState
    shaderBase:       u64     // Shader compilations before the scene was set.
    imageLoads:       Streaming.LoaderStats
    meshLoads:        Streaming.LoaderStats
    swappedPipelines: u32
    frames:           [2] ViewPendingFrame
    held:             u64     // Frames held since the view opened.
    completed:        u64     // Frames completed since the view opened.
}

internal impl ViewOutput
{
    // Takes the HUD settings of `view`, and its badges when they changed. The caller holds
    // `view.mutex`.
    mtd takeHudSettings(view: *const View)
    {
        .hudState.settings = view.hudSettings
        if .hudState.quality != view.qualityName
        {
            .hudState.quality = view.qualityName
        }

        if .hudState.ownerRevision != view.badgesRevision
        {
            .hudState.owner         = view.badges
            .hudState.ownerRevision = view.badgesRevision
        }
    }

    // Retires an owned view's pick copy when its wait finishes.
    mtd publishReadyPick(view: *View, renderer: *Renderer, pickCopy: *ViewPickCopy, signaled: u64)
    {
        if not pickCopy.pending()
        {
            return
        }

        var failure: Swag.Error
        catch .published.notifier.check("wait for a pick copy", pickCopy.readback.ticket.value) into failure
        let failed = not failure.isEmpty()
        if not failed and signaled < pickCopy.readback.ticket.value
        {
            return
        }

        renderer.finishFrames()
        .presenting.wait()
        let device = renderer.device
        if let error = failure.value() where Gpu.isDeviceLoss(error)
        {
            // A frame copy can be waiting on the same timeline. Publish its failure first,
            // so that it retains its frame completion timestamps.
            .published.publishReady(view, device, renderer.profiler())
            view.failDevice(Errors.message(error))
        }

        if failed
        {
            pickCopy.cancel()
        }

        pickCopy.publish(view, device)
        if failed
        {
            pickCopy.release(device)
        }
    }

    // Holds the next frame, which draws `request` posed by `players` into `target`.
    mtd hold(request: FrameRequest, players: [..] const AnimationPlayer, target: TargetHandle, mirrored: bool)->*ViewPendingFrame
    {
        Swag.assert(.held - .completed < cast(u64, .frames.count), "a view holds more frames than it can complete")
        let frame = ref .frames[.held % cast(u64, .frames.count)]
        .held         += 1
        frame.request = request
        frame.players.clear()
        frame.players.add(players)
        frame.picking       = {}
        frame.mirrored      = mirrored
        frame.pickRegion    = {}
        frame.worldHandoffs = 0
        frame.target        = target
        frame.readback      = false
        return frame
    }

    // Completes the oldest frame held, which rendered with `failure`, or with an empty string.
    // The renderer is done with that frame: capture what it publishes before the jobs of a later
    // frame change it, and hand it to the device thread.
    mtd complete(view: *View, renderer: *Renderer, vulkan: *VulkanDevice, failure: string, deviceLost: bool)
    {
        Swag.assert(.completed < .held, "a view completes a frame it did not hold")
        let frame = ref .frames[.completed % cast(u64, .frames.count)]
        .completed += 1

        // A completed shader cook can replace a mask fallback between submissions. Redraw its
        // depth before trusting tiles produced by the previous pipeline.
        if view.fallbacks and fallbacksChanged(vulkan, ref .swappedPipelines)
        {
            renderer.renewRetainedShadows = true
        }

        // The device thread is done with the frame before once its work returns.
        .presenting.wait()
        let profiler = renderer.profiler()
        let record   = ref .published.current
        with record
        {
            .request = frame.request
            .players.clear()
            .players.add(frame.players.toSlice())
            .picking          = #move frame.picking
            .mirrored         = frame.mirrored
            .pickRegion       = frame.pickRegion
            .failure          = failure
            .drawnMeshRegions = .failure.isEmpty() ? renderer.drawnRegions : 0
            .resolution       = resolutionOf(renderer, .request.width, .request.height)
            .worldHandoffs    = frame.worldHandoffs
            .hasStats         = profiler.hasFrameStats()
            if .hasStats
            {
                .stats.copyFrom(renderer.frameStats())
            }
        }

        if deviceLost
        {
            .published.publish(view, record, deviceLost: true)
            if frame.readback
            {
                .published.releaseReadbacks(view, 1)
            }

            return
        }

        let memory = renderer.memoryReport()
        let cook   = renderer.cookStats()
        let now = Time.monotonicMilliseconds()
        let size = record.resolution
        let policy = renderer.settings.resolution.forTarget(size.outputWidth, size.outputHeight)
        let goal = CameraFrame.renderSize(size.outputWidth, size.outputHeight, policy.clampScale(1), renderer.supportsUpscaling())
        let below = size.renderWidth < goal.width or size.renderHeight < goal.height
        let controller = renderer.dynamicResolution
        .hudState.budgets.checkQuality(size, .hudState.settings.resolution and below and controller.reducedForTime, now)
        let stats = ref record.stats
        .hudState.clocks.update(renderer.device.features().adapterLuid, now)
        .hudState.budgets.checkClocks(.hudState.clocks.cpu, .hudState.clocks.gpu,
                                      stats.gpuTimed and stats.frameMs > 0 ? stats.gpuMs / stats.frameMs : 0, now)
        .hudState.updateWarnings(ref view.hud, memory, now, cook, view.shaderReload().message)
        scope
        {
            Sync.scopedLock(ref view.activity.mutex)
            view.activity.cache = cook
        }

        .hudState.updateReadings(ref view.hud, ref record.stats, memory, record.failure.isEmpty())
        view.publishMemory(memory, ref .hudState.budgets)
        view.publishVirtualShadows(renderer.shadows.virtual.stats)
        let shaders = shaderCompiles(renderer.device)
        reportViewShaders(ref view.activity, cast(u32, shaders.compiled - .shaderBase), shaders.compiling)
        if let device = renderer.deferredPipelines where view.borrowed
        {
            let counts  = renderer.countPipelines()
            let cooking = Math.min(counts.pending, device.pipelineConcurrency())
            reportViewPipelines(ref view.activity, {counts.pending - cooking, cooking, counts.ready, counts.failed})
        }

        let imagesBusy = renderer.imageStreaming and renderer.imageStreaming.loader.needsService(ref .imageLoads)
        let meshesBusy = renderer.meshStreaming and
                         (renderer.meshStreaming.loader.needsService(ref .meshLoads) or
                          renderer.meshStreaming.pendingPacks != 0 or
                          renderer.meshStreaming.pendingCooks != 0)
        reportViewLoads(ref view.activity, renderer.meshStreaming ? .meshLoads : Streaming.LoaderStats{},
                        renderer.imageStreaming ? .imageLoads : Streaming.LoaderStats{})
        settleViewCooks(ref view.activity, not imagesBusy and not meshesBusy)
        scope
        {
            Sync.scopedLock(ref view.activity.mutex)
            view.activity.streaming = imagesBusy or meshesBusy or (renderer.meshStreaming and (renderer.meshStreaming.planner?.clusters.hasLoads() orelse false))
        }

        if record.failure.isEmpty()
        {
            view.snapshot.addFrame(record.request.serial, record.request.requestedAt, .imageLoads, .meshLoads)
            // Continuous requests can pass the last streaming publication without an idle poll.
            // This frame has released its bindings and the next has yet to admit new assets.
            if view.snapshot.openingNeedsSettlement() and not renderer.streamingNeedsService()
            {
                view.recordOpening(.StreamingSettled, Time.monotonicTicks())
            }
        }

        if view.borrowed
        {
            .published.publish(view, record)
            return
        }

        // Check older tickets before submitting this copy. The device executor is free for
        // the next graph even if the GPU is still drawing either frame.
        let readback  = frame.readback
        let source    = frame.target
        let device    = renderer.device
        let published = ref .published
        .presenting.submit(func|view, profiler, device, source, readback, published|()
        {
            published.publishReady(view, device, profiler)
            if readback and published.current.failure.isEmpty()
            {
                published.startReadback(view, device, source)
            }
            else
            {
                published.publish(view, ref published.current)
                if readback
                {
                    published.releaseReadbacks(view, 1)
                }
            }
        },
                           executor: ref view.deviceThread)
    }
}

// Returns the sizes of a frame into a target of `width` by `height` pixels: what the scene passes
// render at with the render scale now, and the target's.
private func resolutionOf(renderer: *Renderer, width, height: u32)->ViewResolution
{
    let size = renderer.renderSize(width, height)
    return {renderWidth: size.width, renderHeight: size.height, outputWidth: width, outputHeight: height}
}

internal func pickRenderedFrame(view: *View,
                                renderer: *Renderer,
                                worlds: *ViewWorlds,
                                animated: bool,
                                rendered: *const RenderedViewFrame,
                                pick: PickRequest,
                                readback: *PickReadback)->ViewPick
    where ends worlds.pose.players
{
    if not view.admitPendingPick(pick.serial)
    {
        return {}
    }

    let request = ref rendered.request
    var result  = ViewPick{frameRequest: request.serial, width: request.width, height: request.height}
    var world: maybe *RenderWorld = ref worlds.extracted
    if rendered.mirrored
    {
        world = null
        for ref slot in worlds.slots where slot.serial == request.serial
        {
            world = ref slot.world
            break
        }
    }

    result.available = world != null
    result.originRevision = world?.originRevision orelse 0
    result.inBounds  = result.available and not rendered.pickRegion.noCamera and
                       pick.x < request.width and pick.y < request.height

    // A split frame answers in the renderedView of its camera only, as a frame of the size of that renderedView.
    let region = rendered.pickRegion.camera
    var x      = pick.x
    var y      = pick.y
    var width  = request.width
    var height = request.height
    if region.width
    {
        result.inBounds = result.inBounds and x >= region.x and y >= region.y and x - region.x < region.width and y - region.y < region.height
        if result.inBounds
        {
            x     -= region.x
            y     -= region.y
            width  = region.width
            height = region.height
        }
    }

    if not result.inBounds
    {
        return result
    }

    // The extracted world can replay the animation players of a retained frame.
    if animated and not rendered.mirrored
    {
        worlds.pose.players.clear()
        worlds.pose.players.add(rendered.players.toSlice())
        worlds.pose.evaluate(ref worlds.extracted)
        worlds.posed = false
    }

    let previousSettings = renderer.settings
    renderer.settings = request.settings
    defer renderer.settings = previousSettings
    catch renderer.beginPickPixel(unwrap world, request.camera, width, height, x, y, readback)
    {
        result.available = false
        result.inBounds  = false
        result.originRevision = 0
    }

    return result
}

// Renders the view to the supplied target, publishing its optional editor snapshot.
// The frame's graph first brings the world of its slot up to date, after extracting a new scene
// `work` names, and runs what `work` asks of the device beside it. With `completed`, the frame
// goes on once this returns, and completes with `completed` while the next frame prepares.
internal func renderViewRequest(renderer: *Renderer,
                                worlds: *ViewWorlds,
                                mirrored: bool,
                                view: *View,
                                target: TargetHandle,
                                water: [..] const WaterSurface,
                                overlays: [..] const IRenderOverlay,
                                pending: *ViewPendingFrame,
                                completed: maybe func||(maybe any),
                                work: *ViewSceneWork,
                                vulkan: *VulkanDevice,
                                output: *ViewOutput) fail
    where pending.picking.generations keeps worlds
{
    let request = ref pending.request
    let world   = worlds.nextWorld(renderer, mirrored, work)
    let prepare = func|worlds, world, view, renderer, mirrored, work, pending, serial = request.serial|(_: Threading.TaskJob) fail
    {
        work.extract(worlds, renderer.profiler())
        worlds.prepare(view, renderer, mirrored, simulationTick: ref pending.request.simulationTick)
        worlds.slots[worlds.slot].serial = serial
        pending.request.originRevision = world.originRevision
    }

    var prepareScene: maybe func||(Threading.TaskJob) fail
    if work.asksDevice()
    {
        prepareScene = func|work, renderer, view, vulkan, output|(_: Threading.TaskJob) fail
        {
            let failure = work.apply(renderer, view, vulkan, ref output.swappedPipelines)
            if not failure.isEmpty()
            {
                fail Swag.SystemError{Errors.mkString(failure)}
            }
        }
    }

    let frame = RenderView{
        camera: request.camera,
        target: target,
        settings: request.settings,
        background: request.background,
        waterBodies: water,
        waterTime: request.waterTime,
        overlays: overlays,
        frameRequest: request.serial}
    if request.picking
    {
        pending.picking = try renderer.renderPickingPrepared(world, prepare, frame, prepareScene, viewDemandOnly: true,
                                                             preparedTick: ref pending.request.simulationTick)
    }
    else
    {
        try renderer.renderPrepared(world, prepare, frame, onComplete: completed, prepareScene: prepareScene, viewDemandOnly: true,
                                    preparedTick: ref pending.request.simulationTick)
    }
}
