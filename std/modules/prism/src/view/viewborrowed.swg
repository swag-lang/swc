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
    scene:             Scene
    worlds:            ViewWorlds
    output:            ViewOutput
    pickReadback:      PickReadback
    pickSerial:        u64
    pickResult:        ViewPick
    targets:           [ViewTargetExchange.Slots] BorrowedViewTarget
    exchange:          ViewTargetExchange
    graphicsCompleted: Swag.AtomicValue!{u64}
    lastWrite:         u64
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
        borrowed.renderer.activity          = ref result.activity
        borrowed.renderer.profileCapture    = ref result.snapshot
        borrowed.renderer.firstPresentation = ref result.firstPresentation
        borrowed.renderer.baker.activity    = ref result.activity
        borrowed.renderer.retainShadowAtlas = true
        borrowed.renderer.interactiveAccelerationWarmup = true
        if ScreenSpaceLighting.supports(gpu.features())
        {
            result.screenSpaceLightingSupported.raise()
        }

        // The text of the view draws after the overlays of the owner.
        result.activity.hud = ref result.hud
        result.hudOverlay.addEmitter(ref result.hud)
        result.hudOverlay.clear()
        result.setShaderDevice(device)
        result.snapshot.recordStartup(.RendererReady)
        result.ready.signal()
        return result
    }

    // Polls retirement and executes at most one requested frame on the device owner thread.
    //
    // Returns false when no request can start. The next frame waits for the previous write by
    // polling on a later owner step. This step may also submit a pick from a retained frame, then
    // a later step publishes the result once its copy completes. The presenter can continue using
    // its previous target while the graphics queue renders the new one.
    // Fails on the wrong thread or when polling the graphics queue reports a device error.
    mtd drawBorrowedRequest()->bool fail
    {
        let borrowed = .borrowed
        if not borrowed or borrowed.owner != Env.Process.currentThreadId()
        {
            fail Errors.BadParameterError{"draw a borrowed Prism view on its device owner thread"}
        }

        return try borrowed.drawRequest(me)
    }

    // Takes the newest completed zero-copy frame after the owner has polled the graphics queue.
    // The presenter borrows the target until [[Prism.View.releaseBorrowedFrame]].
    mtd takeBorrowedFrame()->BorrowedViewFrame
    {
        if let borrowed = .borrowed
        {
            return borrowed.exchange.take(borrowed.graphicsCompleted.load())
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
        .exchange.discardReady()
        let draining = .exchange.drainTicket()
        Swag.require(draining.ready, "release every borrowed Prism frame before closing its view")
        let gpu: Gpu.IDevice = .backend
        catch gpu.wait(draining.ticket)
        catch gpu.wait(.pickReadback.ticket)
        gpu.destroyBuffer(.pickReadback.buffer)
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
        if .lastWrite > completed
        {
            return false
        }

        .startPick(view)
        if not view.hasRequest()
        {
            if .renderer.streamingNeedsService()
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

        var published = false
        defer
        {
            if not published
            {
                let last = .backend.graphicsTicket()
                .lastWrite = last.value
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
            request        = view.wanted
            view.requested = false
            statistics     = view.pipelineStatistics
            profiling      = view.profiling or (view.hudSettings.visible and view.hudSettings.frameRate)
            .output.hudState.settings = view.hudSettings
            if .output.hudState.ownerRevision != view.badgesRevision
            {
                .output.hudState.owner         = view.badges
                .output.hudState.ownerRevision = view.badgesRevision
            }

            if let scene = view.scene
            {
                view.scene = null
                .scene     = #move deref scene
                Memory.delete(scene)
                if .pickReadback.ticket.isValid()
                {
                    .pickResult.available = false
                    .pickResult.inBounds  = false
                }

                .exchange.discardReady()
                for ref rendered in .output.published.recent
                {
                    rendered.request.serial = 0
                }

                reportViewActivity(ref view.activity, .Upload)
                .sceneNeedsUpload = true
                .variant = NoVariant
            }

            if .sceneNeedsUpload
            {
                work.scene         = ref .scene
                work.settings      = request.settings
                view.uploaded      = request.settings
                view.sceneUploaded = true
            }

            if view.variant != .variant
            {
                work.shown   = ref .scene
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

        if view.fallbacks and .backend.usesSoftwareAdapter()
        {
            request.settings = softwareInteractiveSettings(request.settings)
            work.settings    = softwareInteractiveSettings(work.settings)
        }

        let profiler = .renderer.profiler()
        profiler.setEnabled(profiling or statistics or view.snapshot.isRecording())
        profiler.setPipelineStatistics(statistics)
        if work.relight and work.environment.pixels.isEmpty()
        {
            work.environment = Environment.studioImage()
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
        defer .output.complete(view, ref .renderer, .backend, failure)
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
                discard try transition(gpu, slot.target, .ShaderRead, .ColorTarget)
                slot.shaderRead = false
            }

            try renderViewRequest(ref .renderer, ref .worlds, mirrored, view, slot.target, request, .scene.waterSurfaces.toSlice(), .drawn.toSlice(), ref frame.picking, null, ref work, .backend, ref .output)
            .sceneNeedsUpload = false
            if work.shown
            {
                .variant = work.variant
            }

            frame.worldHandoffs = .worlds.received
            let ready = try transition(gpu, slot.target, .ColorTarget, .ShaderRead)
            slot.shaderRead = true
            .lastWrite      = ready.value
            published       = .exchange.publish(lease, slot.target, ready, request.serial)
        } as error
        {
            failure = Format.toString("cannot render the borrowed view: %", Errors.message(error))
        }

        return published
    }

    private func transition(gpu: Gpu.IDevice, target: Gpu.TargetHandle, before, after: Gpu.ResourceState)->Gpu.SubmitTicket fail
    {
        var commands: Gpu.CommandList
        commands.barrier(Gpu.Barrier.ofTarget(target, .Color, before, after))
        return try gpu.submit({lists: [ref commands]})
    }

    private mtd finishPick(view: *View, gpu: IDevice, completed: u64)
    {
        if not .pickReadback.ticket.isValid() or .pickReadback.ticket.value > completed
        {
            return
        }

        var result = .pickResult
        defer
        {
            .pickReadback.ticket = {}
            view.publishPick(.pickSerial, result)
        }

        scope
        {
            Sync.scopedLock(ref view.mutex)
            if view.scene
            {
                result.available = false
                result.inBounds  = false
            }
        }

        if not result.available
        {
            return
        }

        result.surface = catch .pickReadback.read(gpu)
        {
            result.available = false
            result.inBounds  = false
            return
        }

        result.hit = result.surface.isValid()
    }

    private mtd startPick(view: *View)
    {
        if .pickReadback.ticket.isValid()
        {
            return
        }

        var pick: PickRequest
        var changingScene = false
        scope
        {
            Sync.scopedLock(ref view.mutex)
            changingScene = view.scene != null
            for pending in view.picks where not pending.ready
            {
                pick = pending.request
                break
            }
        }

        if not pick.serial
        {
            return
        }

        let published = ref .output.published
        var result    = ViewPick{frameRequest: published.recent[published.latest].request.serial}
        if not changingScene
        {
            for ref rendered in published.recent where rendered.request.serial == pick.frame
            {
                result = pickRenderedFrame(ref .renderer, ref .worlds, not .scene.animations.isEmpty(), rendered, pick, readback: ref .pickReadback)
                break
            }
        }

        if .pickReadback.ticket.isValid()
        {
            .pickSerial = pick.serial
            .pickResult = result
        }
        else
        {
            view.publishPick(pick.serial, result)
        }
    }
}
