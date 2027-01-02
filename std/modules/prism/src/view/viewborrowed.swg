#global public

using Core, Core.Math

private struct BorrowedViewTarget
{
    target:     Gpu.TargetHandle
    width:      u32
    height:     u32
    shaderRead: bool
}

// Owns the Prism resources of one view, on the host's device owner thread.
#[Swag.NoCopy]
internal struct BorrowedView
{
    backend:           *Gpu.VulkanDevice
    owner:             u64
    renderer:          Renderer
    scene:             Shared!{Scene}
    worlds:            ViewWorlds
    output:            ViewOutput
    pickCopy:          ViewPickCopy
    targets:           [ViewTargetExchange.Slots] BorrowedViewTarget
    exchange:          ViewTargetExchange
    graphicsCompleted: Swag.AtomicValue!{u64}
    lastWrite:         u64     // Graphics value that ends the last frame,
    previousWrite:     u64     // and the one before.
    hostWait:          u64     // Wait of the host thread that a recording follows, or zero.
    waitsForGpu:       bool    // Whether that wait is for the GPU, and not for the rest of the host.
    profilesPipelines: bool    // Whether the device reports its pipeline work to the capture of this view.
    overlays:          Array!{IRenderOverlay}
    drawn:             Array!{IRenderOverlay}     // `overlays`, then the text of the view when it shows.
    hudOverlay:        IRenderOverlay
    variant:           u32 = NoVariant
    sceneNeedsUpload:  bool
}

public impl View
{
    // Opens a view that uses the host's Vulkan device. Call it on the device owner thread.
    //
    // The device must be opened with [[Prism.windowDeviceServices]] and must outlive the view.
    // Requests and scene handoffs queue as for [[Prism.View.start]]. The device owner calls
    // [[Prism.View.drawBorrowedRequest]] to run one frame and [[Prism.View.close]] to release its
    // resources. The view starts no device thread and the host keeps ownership of the device.
    func openBorrowed(device: *Gpu.VulkanDevice)->*View fail
        where result keeps device
    {
        let store = device.shaderStore()
        if not (store is ShaderCache)
        {
            fail Errors.BadParameterError{"a borrowed Prism view requires the application's Prism shader store"}
        }

        let result = Memory.new!{View}()
        defer #fail Memory.delete(result)
        result.wake.init()
        result.ready.init()
        result.fallbacks = device.usesFallbackShaders()
        result.snapshot.recordStartup(.DeviceReady)

        let gpu: Gpu.IDevice = device
        let borrowed         = cast(*BorrowedView, Memory.alloc(#sizeof(BorrowedView), alignment: #alignof(BorrowedView)))
        defer #fail Memory.free(borrowed, #sizeof(BorrowedView))
        deref borrowed = #nodrop BorrowedView{backend: device, owner: Env.Process.currentThreadId(),
                                              renderer: try Renderer.create(gpu, {deferMaterialPipelines: result.fallbacks}),
                                              hudOverlay: ref result.hudOverlay}
        result.borrowed = borrowed
        borrowed.output.shaderBase = shaderCompiles(gpu).compiled
        borrowed.renderer.activity          = ref result.activity
        borrowed.renderer.profileCapture    = ref result.snapshot
        result.snapshot.observeFrames(borrowed.renderer.profiler())
        borrowed.renderer.firstPresentation = ref result.firstPresentation
        borrowed.renderer.baker.activity    = ref result.activity
        borrowed.renderer.retainShadowAtlas = true
        borrowed.renderer.interactiveAccelerationWarmup = true
        borrowed.scene = Shared!{Scene}.create({})
        if ScreenSpaceLighting.supports(gpu.features())
        {
            result.screenSpaceLightingSupported.raise()
        }

        // The text of the view draws after the overlays of the owner.
        result.activity.hud = ref result.hud
        result.hudOverlay.addEmitter(ref result.hud)
        result.hudOverlay.clear()
        borrowed.profilesPipelines = device.attachPipelineProfile(deviceProfile(ref result.snapshot))
        result.setShaderDevice(device)
        result.recordDeviceProfile(device)
        result.snapshot.recordStartup(.RendererReady)
        result.ready.signal()
        return result
    }

    // Polls retirement and executes at most one requested frame on the device owner thread.
    //
    // Returns whether this step submitted a frame for presentation. [[Prism.View.status]] reports
    // the most recent request completed or failed. The next frame can start while the GPU draws
    // this one, and the one after waits for it by polling on a later owner step. This step may also submit a pick from a retained frame, then
    // a later step publishes the result once its copy completes. The presenter can continue using
    // its previous target while the graphics queue renders the new one.
    // Fails on the wrong thread, on a graphics-queue polling error or if rendering discovers
    // device loss. Device loss completes queued frame requests and wakes pending picks.
    mtd drawBorrowedRequest()->bool fail
    {
        let borrowed = .borrowed
        if not borrowed or borrowed.owner != Env.Process.currentThreadId()
        {
            fail Errors.BadParameterError{"draw a borrowed Prism view on its device owner thread"}
        }

        catch
        {
            return try borrowed.drawRequest(me)
        } as error
        {
            if Gpu.isDeviceLoss(error)
            {
                .failDevice(Errors.message(error))
            }

            fail error
        }
    }

    // Takes the newest completed zero-copy frame after the owner has polled the graphics queue.
    // The presenter borrows the target until [[Prism.View.releaseBorrowedFrame]].
    mtd takeBorrowedFrame()->BorrowedViewFrame
    {
        if let borrowed = .borrowed
        {
            let frame = borrowed.exchange.take(borrowed.graphicsCompleted.load())
            if frame.lease.isValid() and .snapshot.isRecording()
            {
                .snapshot.recordTake(frame.serial, Time.monotonicTicks())
            }

            return frame
        }

        return {}
    }

    // Releases a taken target after removing its painter wrapper and submitting its final use.
    // Use the last sampling ticket of this device's graphics queue, or zero if it was never sampled.
    mtd releaseBorrowedFrame(lease: ViewTargetLease, lastUse: Gpu.SubmitTicket = {})->bool
    {
        if let borrowed = .borrowed where borrowed.backend.ownsTicket(lastUse)
        {
            return borrowed.exchange.release(lease, lastUse)
        }

        return false
    }
}

internal impl BorrowedView
{
    mtd close()
    {
        Swag.require(.owner == Env.Process.currentThreadId(), "close a borrowed Prism view on its device owner thread")
        .followWait(.renderer.profileCapture, "")
        if .profilesPipelines
        {
            discard .backend.attachPipelineProfile(null)
            .renderer.profileCapture?.waitDeviceWork()
            .profilesPipelines = false
        }

        .exchange.discardReady()
        let draining = .exchange.drainTicket()
        Swag.require(draining.ready, "release every borrowed Prism frame before closing its view")
        let gpu: Gpu.IDevice = .backend
        catch gpu.wait(draining.ticket)
        .pickCopy.release(gpu)
        for slot in .targets where slot.target.isValid()
        {
            gpu.destroyTarget(slot.target)
        }

        for overlay in .overlays
        {
            overlay.release(gpu)
        }

        .hudOverlay.release(gpu)
    }

    mtd drawRequest(view: *View)->bool fail
    {
        let gpu: Gpu.IDevice = .backend
        let latest = .backend.graphicsTicket()
        if not (try .backend.pollTicket(latest))
        {
            // Earlier submissions can finish while the latest host submission is still pending.
            discard gpu.isComplete(latest)
        }

        let completed = .backend.graphicsCompleted()
        .graphicsCompleted.store(completed)
        .finishPick(view, gpu, completed)

        // The CPU prepares a frame while the GPU draws the one before, as many as the slots of the renderer.
        // A third one would wait for its slot on the thread of the host.
        if .previousWrite > completed
        {
            if not .waitsForGpu or not .hostWait
            {
                .followWait(ref view.snapshot, "Wait for the GPU to end a frame")
                .waitsForGpu = .hostWait != 0
            }

            return false
        }

        // Without a frame to draw, the time goes to the host: its interface, its presentation, its own waits.
        if .waitsForGpu
        {
            .followWait(ref view.snapshot, "Host thread between frames")
        }

        let profiler = .renderer.profiler()
        discard try view.pollFrameStats(gpu, profiler)

        .startPick(view)
        if not view.hasRequest()
        {
            if .lastWrite <= completed and .renderer.streamingNeedsService()
            {
                discard try .renderer.serviceStreaming(viewDemandOnly: true)
            }

            return false
        }

        let lease = .exchange.reserve(completed)
        if not lease.isValid()
        {
            return false
        }

        .followWait(ref view.snapshot, "")
        defer .followWait(ref view.snapshot, "Host thread between frames")

        var published = false
        defer
        {
            if not published
            {
                let last = .backend.graphicsTicket()
                .endWrite(last)
                discard .exchange.cancel(lease, last)
            }
        }

        var work:        ViewSceneWork
        var oldOverlays: Array!{IRenderOverlay}
        var lut:         ColorLut
        var changeLut = false
        var request:     FrameRequest
        var profiling, statistics: bool
        scope
        {
            Sync.scopedLock(ref view.mutex)
            request               = view.wanted
            request.sceneRevision = view.sceneRevision
            view.requested        = false
            statistics            = view.pipelineStatistics
            profiling             = view.profiling or (view.hudSettings.visible and view.hudSettings.frameRate)
            .output.takeHudSettings(view)

            if let scene = view.scene
            {
                view.scene = null
                .scene     = Shared!{Scene}.create(#move deref scene)
                Memory.delete(scene)
                .exchange.discardReady()
                .output.published.forgetRecent()

                reportViewActivity(ref view.activity, .Upload)
                .sceneNeedsUpload = true
                .variant = NoVariant
            }

            if .sceneNeedsUpload
            {
                work.scene         = .scene.get()
                work.sceneOwner    = .scene
                work.settings      = request.settings
                view.uploaded      = request.settings
                view.sceneUploaded = true
            }

            if view.variant != .variant
            {
                work.shown   = .scene.get()
                work.variant = view.variant
            }

            if view.playersSet
            {
                .worlds.players.clear()
                .worlds.players.add(view.players.toSlice())
                .worlds.posed   = false
                view.playersSet = false
            }

            if view.overlaysSet
            {
                swap(ref .overlays, ref oldOverlays)
                .overlays.add(view.overlays.toSlice())
                view.overlaysSet = false
            }

            if view.relight
            {
                work.relight     = true
                work.environment = #move view.environment
                work.options     = Renderer.StudioOptions
                work.extractSun  = view.extractSun
                view.relight     = false
            }

            if view.colorLutSet
            {
                lut              = #move view.colorLut
                changeLut        = true
                view.colorLutSet = false
            }
        }

        for overlay in oldOverlays where not .overlays.contains(overlay)
        {
            overlay.release(gpu)
        }

        var mirrored: bool
        scope
        {
            Sync.scopedLock(ref view.handoffMutex)
            mirrored = view.handoff != null
        }

        work.cameraScene = .scene.get()
        work.eye = request.camera.position()
        work.allViews = mirrored
        if view.fallbacks and .backend.usesSoftwareAdapter()
        {
            request.settings = softwareInteractiveSettings(request.settings)
            work.settings    = softwareInteractiveSettings(work.settings)
        }

        profiler.setEnabled(profiling or statistics or view.snapshot.isRecording())
        profiler.setPipelineStatistics(statistics)
        if work.relight and work.environment.pixels.isEmpty()
        {
            work.environment = Environment.studioImage()
            work.extractSun  = false
        }

        .drawn.clear()
        .drawn.add(.overlays.toSlice())
        if .output.hudState.settings.visible or view.snapshot.isActive()
        {
            .drawn.add(.hudOverlay)
        }

        .output.hudState.updateModes(ref view.hud, request.settings)
        let slot  = ref .targets[lease.slot - 1]
        let frame = .output.hold(request, .worlds.players.toSlice(), slot.target, mirrored)
        var failure: String
        var deviceLost = false
        defer .output.complete(view, ref .renderer, .backend, failure, deviceLost)
        catch
        {
            if changeLut
            {
                try .renderer.setColorLut(ref lut)
            }

            if not slot.target.isValid() or
               slot.width != request.width or
               slot.height != request.height
            {
                gpu.destroyTarget(slot.target)
                deref slot  = {}
                slot.target = try gpu.createTarget({width: request.width, height: request.height, sampled: true})
                slot.width  = request.width
                slot.height = request.height
            }
            else if slot.shaderRead
            {
                discard try transition(gpu, slot.target, .ShaderRead, .ColorTarget, request.serial)
                slot.shaderRead = false
            }

            scope
            {
                // The host draws its interface on this thread: no pass may hold it for a pipeline.
                let later = .backend.leavePipelinesToLanes(view.fallbacks)
                defer discard .backend.leavePipelinesToLanes(later)
                try renderViewRequest(ref .renderer, ref .worlds, mirrored, view, slot.target, .scene.get()!.waterSurfaces.toSlice(), .drawn.toSlice(), frame, null, ref work, .backend, ref .output)
            }

            .sceneNeedsUpload = false
            if work.shown
            {
                .variant = work.variant
            }

            frame.worldHandoffs = .worlds.received
            let ready = try transition(gpu, slot.target, .ColorTarget, .ShaderRead, request.serial)
            slot.shaderRead = true
            .endWrite(ready)
            var offeredAt: u64
            published = .exchange.publishOffer(lease, slot.target, ready, request.serial,
                                               frame.request.originRevision, frame.request.simulationTick,
                                               view.snapshot.isRecording() ? ref offeredAt : null)
            if offeredAt
            {
                view.snapshot.recordPublication(request.serial, offeredAt)
            }
        } as error
        {
            if error is Gpu.PipelinePendingError
            {
                // The image before stays shown, and the next turn asks for this one again.
                if work.applied
                {
                    .sceneNeedsUpload = false
                    if work.shown
                    {
                        .variant = work.variant
                    }
                }

                Sync.scopedLock(ref view.mutex)
                view.requested = true
                return false
            }

            failure = Format.toString("cannot render the borrowed view: %", Errors.message(error))
            deviceLost = Gpu.isDeviceLoss(error)
            if deviceLost
            {
                fail error
            }
        }

        return published
    }

    // Ends the wait of the host thread that a recording follows, and starts the one called `name`, unless it is empty.
    private mtd followWait(capture: maybe *ProfileSnapshot, name: string)
    {
        let snapshot = capture
        if not snapshot
        {
            return
        }

        if .hostWait
        {
            snapshot.endWait(.hostWait)
        }

        .waitsForGpu = false
        .hostWait    = name != "" and snapshot.isRecording() ? snapshot.beginWait(name) : 0
    }

    // Keeps the graphics values that end the last two frames.
    private mtd endWrite(ticket: Gpu.SubmitTicket)
    {
        .previousWrite = .lastWrite
        .lastWrite     = ticket.value
    }

    private func transition(gpu: Gpu.IDevice, target: Gpu.TargetHandle, before, after: Gpu.ResourceState, requestSerial: u64)->Gpu.SubmitTicket fail
    {
        var commands: Gpu.CommandList
        commands.barrier(Gpu.Barrier.ofTarget(target, .Color, before, after))
        return try gpu.submit({lists: [ref commands], trace: {requestSerial: requestSerial}})
    }

    private mtd finishPick(view: *View, gpu: IDevice, completed: u64)
    {
        if not .pickCopy.pending() or .pickCopy.readback.ticket.value > completed
        {
            return
        }

        .pickCopy.publish(view, gpu)
    }

    private mtd startPick(view: *View)
    {
        if .pickCopy.pending()
        {
            return
        }

        var pick: PickRequest
        scope
        {
            Sync.scopedLock(ref view.mutex)
            if view.firstPick
            {
                pick = view.picks[view.firstPick - 1].request
            }
        }

        if not pick.serial
        {
            return
        }

        let published = ref .output.published
        var result: ViewPick
        if let rendered = published.findPickFrame(pick)
        {
            result = pickRenderedFrame(view, ref .renderer, ref .worlds, not .scene.get()!.animations.isEmpty(), rendered, pick, readback: ref .pickCopy.readback)
        }

        .pickCopy.offer(view, pick.serial, result)
    }
}
