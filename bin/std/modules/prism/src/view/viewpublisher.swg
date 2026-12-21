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
    readback:         u32     // Slot of the publisher's readback that holds the frame's copy.
}

// What the thread of a [[Prism.View]] publishes after each frame, and the frames it keeps for
// picks.
//
// The view's thread captures each frame into one of two records, and the device thread publishes
// them in order. The record of a frame read back without waiting stays until its copy is read,
// while the view's thread captures the next frame into the other record.
#[Swag.NoCopy]
private struct ViewPublisher
{
    recent:   [3] RenderedViewFrame
    latest:   u32
    frames:   [2] ViewFrameRecord
    current:  u32     // Record of the frame captured last.
    waiting:  u32     // One more than the record whose copy waits to be read and published; zero for none.
    readback: TargetReadback
}

internal impl ViewPublisher
{
    // Returns the record of the next frame. The frame of that record has been published.
    mtd capture()->*ViewFrameRecord
    {
        .current = (.current + 1) % cast(u32, .frames.count)
        Swag.assert(.waiting != .current + 1, "a frame record is captured before its frame was published")
        return ref .frames[.current]
    }

    // Copies the frame captured last from `target` into a readback buffer, to be read and
    // published later by [[ViewPublisher.publishWaiting]]. A failed copy publishes the failure.
    mtd startReadback(view: *View, device: IDevice, target: TargetHandle)
    {
        let record = ref .frames[.current]
        catch
        {
            record.readback = try .readback.begin(device, target)
            .waiting        = .current + 1
        } as error
        {
            record.failure = Format.toString("cannot render the scene: %", Errors.message(error))
            record.drawnMeshRegions = 0
            .publish(view, record)
        }
    }

    // Publishes the frame captured last, which reads nothing back.
    mtd publishCurrent(view: *View) => .publish(view, ref .frames[.current])

    // Reads the frame whose copy waits, once the GPU completes it, and publishes it.
    mtd publishWaiting(view: *View, device: IDevice, profiler: *FrameProfiler)
    {
        if not .waiting
        {
            return
        }

        let record = ref .frames[.waiting - 1]
        .waiting = 0
        let reading = profiler.beginWait("readback")
        catch
        {
            record.frame = try .readback.finish(device, record.readback)
        } as error
        {
            record.failure = Format.toString("cannot render the scene: %", Errors.message(error))
            record.drawnMeshRegions = 0
        }

        profiler.endJob(reading)
        .publish(view, record)
    }

    // Hands the frame of `record` to the owner of `view`, and keeps its request and pose for picks.
    mtd publish(view: *View, record: *ViewFrameRecord)
    {
        Sync.scopedLock(ref view.mutex)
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
            if view.sharedFrames
            {
                view.sharedBusy[record.sharedFrame.slot - 1] = true
                view.sharedFrame = record.sharedFrame
            }
            else
            {
                record.sharedFrame.image.close()
            }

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
        let record   = .published.capture()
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
        .hudState.updateWarnings(ref view.hud, memory, Time.monotonicMilliseconds())
        .hudState.updateReadings(ref view.hud, ref record.stats, memory, record.resolution, record.failure.isEmpty())
        view.publishMemory(memory, ref .hudState.budgets)
        reportViewGeometry(ref view.activity, memory.meshVisible, memory.meshMissing)
        view.publishVirtualShadows(renderer.shadows.virtual.stats)
        reportViewShaders(ref view.activity, shaderCompileCount(renderer.device), .shaderBase)
        let images = renderer.imageStreaming ? renderer.imageStreaming.loader.stats() : Streaming.LoaderStats{}
        let meshes = renderer.meshStreaming ? renderer.meshStreaming.loader.stats() : Streaming.LoaderStats{}
        let idle   = not (images.queued or
                          images.reading or
                          images.waiting or
                          images.decoding or
                          meshes.queued or
                          meshes.reading or
                          meshes.waiting or
                          meshes.decoding)
        settleViewCooks(ref view.activity, idle)
        if record.failure.isEmpty()
        {
            view.snapshot.addFrame(record.request.serial, record.hasStats ? ref record.stats : null, images, meshes)
        }

        // The device thread publishes the frame before, whose copy the GPU has had the time of
        // this frame to complete, then copies this frame into a readback buffer. With a later
        // frame held or requested, this frame is published once that frame completes, while the
        // GPU still runs this one; otherwise as soon as the GPU completes it.
        let readback    = frame.readback and record.failure.isEmpty()
        let waitForNext = readback and (.held > .completed or view.hasRequest())
        let source      = frame.target
        let device      = renderer.device
        let published   = ref .published
        .presenting.submit(func|view, profiler, device, source, readback, waitForNext, published|()
        {
            published.publishWaiting(view, device, profiler)
            if readback
            {
                published.startReadback(view, device, source)
            }
            else
            {
                published.publishCurrent(view)
            }

            if not waitForNext
            {
                published.publishWaiting(view, device, profiler)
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
                                overlays: [..] const IRenderOverlay,
                                picking: *PickingBuffer,
                                completed: maybe func||(string),
                                work: *ViewSceneWork,
                                vulkan: *VulkanDevice,
                                output: *ViewOutput) fail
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
