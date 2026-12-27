#global public

using Core, Core.Math

// What one frame of a [[Prism.View]] publishes.
private struct ViewFrameRecord
{
    request:          FrameRequest
    players:          Array!{AnimationPlayer}
    frame:            Pixel.Image
    picking:          PickingBuffer
    sharedFrame:      SharedViewFrame
    failure:          String
    drawnMeshRegions: u32
    resolution:       ViewResolution
    worldHandoffs:    u64
    stats:            FrameStats
    hasStats:         bool
}

#assert(TargetReadback.Slots + View.SharedFrameSlots <= Gpu.VulkanFrameNotifier.MaxSlots)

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
    shared:   [View.SharedFrameSlots] ViewFrameRecord
    targets:  [View.SharedFrameSlots] Gpu.VulkanSharedTarget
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

    mtd forgetSharedFrames()
    {
        for ref record in .shared
        {
            record.request.serial = 0
        }
    }

    // Queues a shared image for publication after Vulkan releases its ownership.
    mtd stageShared()
    {
        let index = .current.sharedFrame.slot - 1
        Swag.assert(not .shared[index].sharedFrame.slot, "a shared frame is still pending")
        swap(ref .current, ref .shared[index])
        .notifier.watch(TargetReadback.Slots + index, .targets[index].ticket)
    }

    // Offers the oldest completed transfer once the presenter has taken the preceding one.
    // A transfer abandoned on scene change or CPU fallback is retired after completion.
    mtd publishSharedReady(view: *View, device: *VulkanDevice)
    {
        for View.SharedFrameSlots
        {
            var next: maybe *ViewFrameRecord
            var ticket = Swag.U64.Max
            for ref record, index in .shared where record.sharedFrame.slot and .targets[index].ticket.value < ticket
            {
                next   = record
                ticket = .targets[index].ticket.value
            }

            if not next
            {
                return
            }

            var offer  = false
            var retire = false
            scope
            {
                Sync.scopedLock(ref view.mutex)
                retire = not view.sharedFrames or view.scene != null or not next.request.serial
                offer  = not retire and not view.sharedFrame.slot
            }

            if not (offer or retire)
            {
                return
            }

            let slot = next.sharedFrame.slot
            catch
            {
                try .notifier.check("wait for shared image ownership", ticket)
                if not try device.waitQueueFor(0, ticket, 0)
                {
                    return
                }

                if offer
                {
                    .publish(view, next)
                    if not next.sharedFrame.slot
                    {
                        return
                    }
                }
            } as error
            {
                next.failure = Format.toString("cannot render the scene: %", Errors.message(error))
                next.drawnMeshRegions = 0
            }

            next.sharedFrame.image.close()
            next.sharedFrame = {}
            device.destroySharedTarget(ref .targets[slot - 1])
            view.releaseSharedFrame(slot)
            if offer and not next.failure.isEmpty()
            {
                .publish(view, next)
                return
            }
        }
    }

    mtd closeSharedTargets(view: *View, device: *VulkanDevice)
    {
        scope
        {
            Sync.scopedLock(ref view.mutex)
            view.sharedFrame.image.close()
        }

        for ref record, index in .shared
        {
            record.sharedFrame.image.close()
            device.destroySharedTarget(ref .targets[index])
        }
    }

    // Copies the captured frame into a reserved buffer. A failed copy publishes the failure.
    mtd startReadback(view: *View, device: IDevice, target: TargetHandle)
    {
        catch
        {
            try .notifier.check("wait for frame copy")
            let slot = try .readback.begin(device, target)
            swap(ref .current, ref .frames[slot])
            .notifier.watch(slot, .readback.slots[slot].ticket)
        } as error
        {
            .current.failure = Format.toString("cannot render the scene: %", Errors.message(error))
            .current.drawnMeshRegions = 0
            .publish(view, ref .current)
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
                .failReadbacks(view, device, Errors.message(error))
                return
            }

            ready += 1
        }

        if not ready
        {
            return
        }

        defer .releaseReadbacks(view, cast(s32, ready))
        for offset in ready - 1
        {
            .readback.skip((.first + cast(u32, offset)) % Slots)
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
                latest.frame = try .readback.read(device, last)
            } as error
            {
                latest.failure = Format.toString("cannot render the scene: %", Errors.message(error))
                latest.drawnMeshRegions = 0
            }

            profiler.endJob(reading)
        }

        .publish(view, latest)
    }

    private mtd failReadbacks(view: *View, device: IDevice, error: string)
    {
        var failed: s32
        for slot in TargetReadback.Slots where .readback.isPending(cast(u32, slot))
        {
            failed += 1
        }

        let last   = (.readback.next + TargetReadback.Slots - 1) % TargetReadback.Slots
        let record = ref .frames[last]
        record.failure = Format.toString("cannot render the scene: %", error)
        record.drawnMeshRegions = 0
        .readback.release(device)
        .first = 0
        .publish(view, record)
        .releaseReadbacks(view, failed)
    }

    // Hands the frame of `record` to the owner of `view`, and keeps its request and pose for picks.
    mtd publish(view: *View, record: *ViewFrameRecord)
    {
        Sync.scopedLock(ref view.mutex)
        if record.request.serial <= view.frameSerial or
           (record.sharedFrame.slot and (not view.sharedFrames or view.sharedFrame.slot))
        {
            return
        }

        if record.failure.isEmpty()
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
            rendered.request = record.request
            rendered.players.clear()
            rendered.players.add(record.players.toSlice())
        }

        if record.sharedFrame.slot
        {
            view.sharedFrame   = record.sharedFrame
            record.sharedFrame = {}
        }

        view.frame            = #move record.frame
        view.picking          = #move record.picking
        view.frameSerial      = record.request.serial
        view.framePending     = true
        view.failure          = #move record.failure
        view.drawnMeshRegions = record.drawnMeshRegions
        view.resolution       = record.resolution
        view.worldHandoffs    = record.worldHandoffs
        if record.hasStats
        {
            view.stats.copyFrom(ref record.stats)
        }

        view.ready.signal()
    }
}

// A frame of a [[Prism.View]] rendered and not yet completed: what it publishes once complete.
private struct ViewPendingFrame
{
    request:       FrameRequest
    players:       Array!{AnimationPlayer}
    picking:       PickingBuffer
    sharedFrame:   SharedViewFrame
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
    // Holds the next frame, which draws `request` posed by `players` into `target`.
    mtd hold(request: FrameRequest, players: [..] const AnimationPlayer, target: TargetHandle)->*ViewPendingFrame
    {
        Swag.assert(.held - .completed < cast(u64, .frames.count), "a view holds more frames than it can complete")
        let frame = ref .frames[.held % cast(u64, .frames.count)]
        .held         += 1
        frame.request = request
        frame.players.clear()
        frame.players.add(players)
        frame.picking       = {}
        frame.sharedFrame   = {}
        frame.worldHandoffs = 0
        frame.target        = target
        frame.readback      = false
        return frame
    }

    // Completes the oldest frame held, which rendered with `failure`, or with an empty string.
    // The renderer is done with that frame: capture what it publishes before the jobs of a later
    // frame change it, and hand it to the device thread.
    mtd complete(view: *View, renderer: *Renderer, vulkan: *VulkanDevice, failure: string)
    {
        Swag.assert(.completed < .held, "a view completes a frame it did not hold")
        let frame = ref .frames[.completed % cast(u64, .frames.count)]
        .completed += 1

        // A completed shader cook can replace a mask fallback between submissions. Redraw its
        // depth before trusting tiles produced by the previous pipeline.
        if view.fallbacks and fallbacksChanged(vulkan, ref .swappedPipelines)
        {
            renderer.dropRetainedShadows = true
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
            .sharedFrame      = frame.sharedFrame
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

        let memory = renderer.memoryReport()
        let cook   = renderer.cookStats()
        .hudState.updateWarnings(ref view.hud, memory, Time.monotonicMilliseconds(), cook, view.shaderReload().message)
        scope
        {
            Sync.scopedLock(ref view.activity.mutex)
            view.activity.cache = cook
        }

        .hudState.updateReadings(ref view.hud, ref record.stats, memory, record.resolution, record.failure.isEmpty())
        view.publishMemory(memory, ref .hudState.budgets)
        reportViewResidency(ref view.activity, memory)
        view.publishVirtualShadows(renderer.shadows.virtual.stats)
        if not view.borrowed
        {
            reportViewShaders(ref view.activity, shaderCompileCount(renderer.device), .shaderBase)
        }

        let imagesBusy = renderer.imageStreaming and renderer.imageStreaming.loader.needsService(ref .imageLoads)
        let meshesBusy = renderer.meshStreaming and
                         (renderer.meshStreaming.loader.needsService(ref .meshLoads) or
                          renderer.meshStreaming.pendingPacks != 0 or
                          renderer.meshStreaming.pendingCooks != 0)
        settleViewCooks(ref view.activity, not imagesBusy and not meshesBusy)
        if record.failure.isEmpty()
        {
            view.snapshot.addFrame(record.request.serial, record.hasStats ? ref record.stats : null, .imageLoads, .meshLoads)
        }

        if record.sharedFrame.slot
        {
            .published.stageShared()
            return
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

internal func pickRenderedFrame(renderer: *Renderer,
                                worlds: *ViewWorlds,
                                mirrored: bool,
                                animated: bool,
                                rendered: *const RenderedViewFrame,
                                pick: PickRequest)->ViewPick
    where ends worlds.pose.players
{
    let request = ref rendered.request
    var result  = ViewPick{
        frameRequest: request.serial,
        width: request.width,
        height: request.height,
        available: true,
        inBounds: pick.x < request.width and pick.y < request.height}
    if not result.inBounds
    {
        return result
    }

    // The extracted world takes the pose of the picked frame again; a received one is not posed.
    if animated and not mirrored
    {
        worlds.pose.players.clear()
        worlds.pose.players.add(rendered.players.toSlice())
        worlds.pose.evaluate(ref worlds.extracted)
        worlds.posed = false
    }

    renderer.settings = request.settings
    result.surface    = catch renderer.pickPixel(worlds.world(mirrored),
                                                 request.camera,
                                                 request.width,
                                                 request.height,
                                                 pick.x,
                                                 pick.y)
    {
        result.available = false
        result.inBounds  = false
        return result
    }

    result.hit = result.surface.isValid()
    return result
}

// Renders the same view to a shared or local target, publishing its optional editor snapshot.
// The frame's graph first brings the world of its slot up to date, after extracting a new scene
// `work` names, and runs what `work` asks of the device beside it. With `completed`, the frame
// goes on once this returns, and completes with `completed` while the next frame prepares.
internal func renderViewRequest(renderer: *Renderer,
                                worlds: *ViewWorlds,
                                mirrored: bool,
                                view: *View,
                                target: TargetHandle,
                                request: FrameRequest,
                                water: [..] const WaterSurface,
                                overlays: [..] const IRenderOverlay,
                                picking: *PickingBuffer,
                                completed: maybe func||(string),
                                work: *ViewSceneWork,
                                vulkan: *VulkanDevice,
                                output: *ViewOutput) fail
    where picking.generations keeps worlds
{
    let slot    = worlds.nextSlot()
    let world   = ref worlds.slots[slot].world
    let prepare = func|worlds, view, renderer, mirrored, slot, work|(_: Threading.TaskJob) fail
    {
        work.extract(worlds, renderer.profiler())
        worlds.prepare(view, renderer, mirrored, slot)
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
        overlays: overlays}
    if request.picking
    {
        deref picking = try renderer.renderPickingPrepared(world, prepare, frame, prepareScene, viewDemandOnly: true)
    }
    else
    {
        try renderer.renderPrepared(world, prepare, frame, completed, prepareScene, viewDemandOnly: true)
    }
}
