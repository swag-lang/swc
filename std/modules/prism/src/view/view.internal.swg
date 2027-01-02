#global public

using Core, Core.Math, Swag

internal impl View
{
    // Publishes a new timing sample with the view mutex held, after its request is complete.
    mtd updateFrameStats(stats: *const FrameStats)
        where ends .stats.jobs
        where ends .stats.passes
    {
        if stats.frameRequest > .stats.frameRequest and stats.frameRequest <= .frameSerial
        {
            .stats.copyFrom(stats)
        }
    }

    // Polls on the device owner once submissions stop, even if a different GPU queue is still busy.
    mtd pollFrameStats(device: IDevice, profiler: *FrameProfiler)->bool fail
    {
        let measured = profiler.frameStats().frameRequest
        defer
        {
            let stats = profiler.frameStats()
            if stats.frameRequest != measured
            {
                Sync.scopedLock(ref .mutex)
                .updateFrameStats(stats)
            }
        }

        return try profiler.poll(device)
    }

    // Retires queued requests when the device is lost.
    mtd failDevice(message: #move String)
    {
        var retired: ProfileRequestRetirement
        defer .snapshot.recordRequestRetirement(.DeviceLoss, retired)
        Sync.scopedLock(ref .mutex)
        retired = .retireDeviceFailure(#move message, 0)
    }

    // Call with the view mutex held so the terminal state follows the frame result atomically.
    mtd retireDeviceFailure(message: #move String, failedRequest: u64)->ProfileRequestRetirement
    {
        if .deviceFailed.isRaised()
        {
            return {}
        }

        var retired: u64

        // A rendered failure already carries its own error and timestamps. A loss found
        // while idle or picking leaves the last completed frame's timestamps in place.
        if not failedRequest or failedRequest != .frameSerial or failedRequest != .serial
        {
            .failure = #move message
            if .frameSerial != .serial
            {
                retired                  = .serial
                .frameSerial             = .serial
                .completedTiming         = {}
                .completedOriginRevision = 0
                .completedSimulationTick = {}
            }
        }

        .deviceLossFrame      = failedRequest
        .deviceLossObservedAt = Time.monotonicTicks()
        discard .deviceFailed.raise()
        .requested        = false
        .framePending     = false
        .drawnMeshRegions = 0

        var slot = .lastPick
        while slot
        {
            let pick = ref .picks[slot - 1]
            .finishPick(deref pick, {})
            slot = pick.previous
        }

        .pickSlots.clear()
        .picks.clear()
        .firstPick, .lastPick, .freePick = 0
        .ready.signal()
        .wake.signal()
        return {retired, .deviceLossObservedAt}
    }

    // Reports whether the owner asked for a frame that the view's thread has not taken yet.
    mtd hasRequest()->bool
    {
        Sync.scopedLock(ref .mutex)
        return .requested
    }

    mtd failStartup(message: #move String, error: any, validation: #move Gpu.VulkanValidationReport = {})
    {
        var details = ViewStartupFailure.capture(error)
        var retired: ProfileRequestRetirement
        defer .snapshot.recordRequestRetirement(.StartupFailure, retired)

        Sync.scopedLock(ref .mutex)
        if .requested and .snapshot.isRecording()
        {
            retired = {.wanted.serial, Time.monotonicTicks()}
        }

        .failure           = #move message
        .startupFailure    = #move details
        .startupValidation = #move validation
        .startupFailed     = true
        .frameSerial       = .serial
        .requested         = false
        .ready.signal()
    }

    func worker(thread: *const Threading.Thread)
    {
        if thread.requestEnd.isRaised()
        {
            return
        }

        discard Swag.setCurrentThreadName("Prism View")
        let view     = cast(*View, unwrap thread.userParam)
        let activity = ref view.activity

        // The HUD may need text on the first frame. Build its CPU atlas while Vulkan opens.
        var hudFont: Swag.Work
        if Swag.workerCount()
        {
            hudFont.submit(func|view|()
            {
                let start = snapshotNow()
                discard DebugDraw.debugFont()
                discard view.snapshot.recordStartupWork("Prepare HUD font atlas", start)
            })
        }

        let options = DeviceOptions{shaderFallbacks: view.fallbacks, adapterId: view.adapterId,
                                    preferredCoreFeatures: view.preferredCoreFeatures}
        var startupValidation: Gpu.VulkanValidationReport
        let device  = catch openObservedDevice(options,
                                               func|activity|() { reportViewActivity(activity, .Shaders) },
                                               ref view.snapshot, ref startupValidation) as error
        {
            view.failStartup(Format.toString("cannot open a graphics device: %", Errors.message(error)), error, #move startupValidation)
            return
        }

        startupValidation = {}
        defer closeDevice(device)
        view.snapshot.recordStartup(.DeviceReady)
        if thread.requestEnd.isRaised()
        {
            return
        }

        let vulkan = assume cast(*VulkanDevice, device)

        shadersOf(vulkan).viewActivity = activity
        vulkan.observePipelines(viewPipelineObserver(activity))
        view.setShaderDevice(vulkan)
        defer view.setShaderDevice(null)

        let rendererStart = snapshotNow()
        var renderer      = catch Renderer.create(device, {deferMaterialPipelines: view.fallbacks}) as error
        {
            view.failStartup(Format.toString("cannot prepare the 3D renderer: %", Errors.message(error)), error, vulkan.validationReport())
            return
        }

        discard view.snapshot.recordStartupWork("Create renderer", rendererStart)
        view.snapshot.recordStartup(.RendererReady)

        // The view's own text draws after the owner's overlays, and is released with them.
        view.activity.hud = ref view.hud
        view.hudOverlay.addEmitter(ref view.hud)
        view.hudOverlay.clear()
        let hudOverlay: IRenderOverlay = ref view.hudOverlay

        renderer.retainShadowAtlas = true
        renderer.activity          = activity
        renderer.profileCapture    = ref view.snapshot
        view.snapshot.observeFrames(renderer.profiler())
        renderer.firstPresentation = ref view.firstPresentation
        renderer.baker.activity    = activity
        renderer.interactiveAccelerationWarmup = true
        if ScreenSpaceLighting.supports(device.features())
        {
            view.screenSpaceLightingSupported.raise()
        }

        if view.fallbacks
        {
            let startupShaders = shaderCompiles(device).compiled
            if startupShaders
            {
                reportViewShaders(activity, cast(u32, startupShaders), 0)
            }
        }

        view.recordDeviceProfile(vulkan, vulkan.validationReport())
        view.ready.signal()

        // The scene is kept for later updates; frames draw from the world extracted from it, or
        // from the one an attached hand-off carries.
        var scene = Shared!{Scene}.create({})
        var shownVariant = NoVariant
        var cookGeneration = 0_u64
        var worlds:        ViewWorlds
        var output:        ViewOutput
        var pickRequests:  [8] PickRequest
        var pickCopy:      ViewPickCopy
        var target:        TargetHandle
        var width, height: u32
        defer device.destroyTarget(target)

        // Overlays drawn by the frames, and every overlay given since the view opened, so that each
        // one is released on this thread once.
        var overlays: Array!{IRenderOverlay}
        var known:    Array!{IRenderOverlay}
        var drawn:    Array!{IRenderOverlay}     // `overlays`, then the view's text when it shows.
        known.add(hudOverlay)
        defer
        {
            for overlay in known
            {
                overlay.release(device)
            }
        }

        // The device thread runs the device jobs of every frame, then copies the frame into a
        // readback buffer and publishes it once the GPU completes it. A frame drawn into the
        // view's own target returns from the renderer once this thread has run its jobs: while the
        // device thread and the pool record and submit its passes, this thread takes the next
        // request and prepares the next frame, which completes this one before its own device jobs
        // start. This thread uses the device itself only once the frames are complete and the
        // device thread is done (`presenting`), so the device is used by one thread at a time.
        var renderedViews:          Array!{RenderViewConfig}
        var renderedViewsDevice:     RenderedViewsDevice
        var renderViewPivot:      f32
        view.deviceThread.start("Prism Device")
        defer view.deviceThread.close()
        renderer.deviceThread = ref view.deviceThread
        defer
        {
            // A frame still drawn borrows the target, the overlays and `output`.
            renderer.finishFrames()
            output.presenting.wait()
            renderedViewsDevice.release(ref renderer, device)
            output.published.notifier.close()
            pickCopy.release(device)
            output.published.readback.release(device)
        }

        // A completed shader cook can replace a mask fallback between submissions. Redraw its depth
        // before trusting tiles produced by the previous pipeline.
        if view.fallbacks and fallbacksChanged(vulkan, ref output.swappedPipelines)
        {
            renderer.renewRetainedShadows = true
        }

        let softwareInteractive = view.fallbacks and vulkan.usesSoftwareAdapter()
        var servicing, pollingProfile = false
        var observed = 0_u64
        for
        {
            if view.deviceFailed.isRaised()
            {
                renderer.finishFrames()
                output.presenting.wait()
                // Leave the view and its profiling state available until its owner closes it.
                view.wake.wait()
                if thread.requestEnd.isRaised()
                {
                    return
                }

                continue
            }

            // Finish submitting a frame when no request can overlap it. Its copy must reach
            // the queue before it can return a readback slot.
            if renderer.hasFrameInFlight() and (not view.hasRequest() or not output.published.hasReadbackRoom())
            {
                renderer.finishFrames()
            }

            var woke = true
            let notified = output.published.notifier.signaledTicket()
            let pickReady = pickCopy.pending() and notified >= pickCopy.readback.ticket.value
            if not pickReady and (notified == observed or renderer.hasFrameInFlight())
            {
                let pollProfile = pollingProfile and not renderer.hasFrameInFlight()
                let reason = servicing ? "Wait for a streaming poll or view request" :
                             (pollProfile ? "Wait for a profile poll or view request" : "Wait for a view request")
                let waiting = view.snapshot.beginWait(reason)
                defer view.snapshot.endWait(waiting)
                if servicing or pollProfile
                {
                    const ProfilePollIntervalMs = 8_s64
                    let milliseconds = servicing ? cast(s64, StreamingScheduler.PollIntervalMs) : ProfilePollIntervalMs
                    woke = catch view.wake.waitFor(Time.Duration.fromMilliseconds(milliseconds)) orelse true
                }
                else
                {
                    view.wake.wait()
                }
            }

            if thread.requestEnd.isRaised()
            {
                return
            }

            let signaled = output.published.notifier.signaledTicket()
            output.publishReadyPick(view, ref renderer, ref pickCopy, signaled)

            if (signaled != observed or pollingProfile) and not renderer.hasFrameInFlight()
            {
                output.presenting.wait()
                let profiler = renderer.profiler()
                if signaled != observed
                {
                    output.published.publishReady(view, device, profiler)
                    observed = signaled
                }

                catch
                {
                    pollingProfile = try view.pollFrameStats(device, profiler)
                } as error
                {
                    pollingProfile = false
                    if Gpu.isDeviceLoss(error)
                    {
                        view.failDevice(Errors.message(error))
                    }
                }
            }

            if view.deviceFailed.isRaised()
            {
                continue
            }

            if not woke
            {
                if servicing
                {
                    catch
                    {
                        servicing = try renderer.serviceStreaming(viewDemandOnly: true)
                        if not servicing
                        {
                            view.recordOpening(.StreamingSettled, Time.monotonicTicks())
                        }
                    } as error
                    {
                        servicing = false
                        Sync.scopedLock(ref view.mutex)
                        view.failure = Errors.message(error)
                        view.ready.signal()
                    }
                }

                continue
            }

            // Take the work out of the shared fields, then render without the lock.
            var newScene:       maybe *Scene
            var replacingScene     = false
            var newEnvironment: Pixel.Image
            var newColorLut:    ColorLut
            var changeColorLut     = false
            var request:        FrameRequest
            var requested          = false
            var extractSun         = false
            var relight            = false
            var variant:        u32
            var profiling          = true
            var uploadSettings: RenderSettings
            var pipelineStatistics = false
            var mirrored           = false
            var newOverlays        = false
            var renderOverlaysVisible = true
            var pickThrough, pickCount: u64
            scope
            {
                Sync.scopedLock(ref view.mutex)
                if view.deviceFailed.isRaised()
                {
                    continue
                }

                newScene              = view.scene
                view.scene            = null
                variant               = view.variant
                uploadSettings        = view.settings
                request               = view.wanted
                request.sceneRevision = view.sceneRevision
                if softwareInteractive
                {
                    uploadSettings   = softwareInteractiveSettings(uploadSettings)
                    request.settings = softwareInteractiveSettings(request.settings)
                }

                if not pickCopy.pending()
                {
                    pickThrough = view.pickSerial
                    pickCount   = view.collectPendingPicks(0, pickThrough, pickRequests)
                }

                requested = view.requested
                output.takeHudSettings(view)

                pipelineStatistics = view.pipelineStatistics
                profiling = view.profiling or
                            view.snapshot.isRecording() or
                            pipelineStatistics or
                            (view.hudSettings.visible and view.hudSettings.frameRate)
                if newScene
                {
                    replacingScene     = view.sceneUploaded
                    view.uploaded      = uploadSettings
                    view.sceneUploaded = true
                }

                if requested
                {
                    requested = output.published.hasReadbackRoom()
                }

                if requested
                {
                    view.requested = false
                    if view.colorLutSet
                    {
                        newColorLut      = #move view.colorLut
                        changeColorLut   = true
                        view.colorLutSet = false
                    }
                }

                if view.playersSet
                {
                    worlds.players.clear()
                    worlds.players.add(view.players.toSlice())
                    view.playersSet = false
                    worlds.posed    = false
                }

                if view.relight
                {
                    newEnvironment = #move view.environment
                    extractSun     = view.extractSun
                    relight        = true
                    view.relight   = false
                }

                renderViewPivot = view.renderViewPivot
                renderOverlaysVisible = view.renderOverlaysVisible
                if view.renderViewsSet
                {
                    renderedViews.clear()
                    renderedViews.add(view.renderViews.toSlice())
                    view.renderViewsSet = false
                    newOverlays   = true
                }

                if view.overlaysSet
                {
                    overlays.clear()
                    overlays.add(view.overlays.toSlice())
                    view.overlaysSet = false
                    newOverlays      = true
                }
            }

            // Read after the request, so a request made once the hand-off is detached never
            // draws it.
            scope
            {
                Sync.scopedLock(ref view.handoffMutex)
                mirrored = view.handoff != null
            }

            // Picks read the published frames, and the other work below uses the device or what
            // the frames read: complete the frame still drawn, and let the device thread publish
            // it, first.
            let profiler  = renderer.profiler()
            let measuring = profiler.isEnabled() != profiling or profiler.isPipelineStatisticsEnabled() != pipelineStatistics
            if pickCount or
               newScene or
               relight or
               changeColorLut or
               newOverlays or
               measuring
            {
                renderer.finishFrames()
                output.presenting.wait()
            }

            var pickIndex = 0_u64
            while pickIndex < pickCount
            {
                let pick = pickRequests[pickIndex]
                pickIndex += 1
                let published = ref output.published
                var result: ViewPick
                var canRead = true
                catch published.notifier.check("start a pick copy")
                {
                    canRead = false
                }

                if let rendered = published.findPickFrame(pick) where canRead
                {
                    result = pickRenderedFrame(view, ref renderer, ref worlds, not scene.get()!.animations.isEmpty(), rendered, pick, ref pickCopy.readback)
                }

                pickCopy.offer(view, pick.serial, result)
                if pickCopy.pending()
                {
                    published.notifier.watch(TargetReadback.Slots, pickCopy.readback.ticket)
                    break
                }

                // Finish the original batch even when its first requests are unavailable.
                if pickIndex == pickCount and pick.serial < pickThrough
                {
                    Sync.scopedLock(ref view.mutex)
                    pickCount = view.collectPendingPicks(pick.serial, pickThrough, pickRequests)
                    pickIndex = 0
                }
            }

            // Release the overlays no longer drawn, and remember the new ones.
            for index in reversed(known.count)
            {
                if known[index] != hudOverlay and not overlays.contains(known[index])
                {
                    known[index].release(device)
                    known.removeAt(index)
                }
            }

            for overlay in overlays where not known.contains(overlay)
            {
                known.add(overlay)
            }

            if renderedViews.isEmpty()
            {
                if renderedViewsDevice.views.count
                {
                    renderer.finishFrames()
                    output.presenting.wait()
                    renderedViewsDevice.release(ref renderer, device)
                }
            }

            drawn.clear()
            if renderOverlaysVisible
            {
                drawn.add(overlays.toSlice())
            }
            if output.hudState.settings.visible or view.snapshot.isActive()
            {
                drawn.add(hudOverlay)
            }

            if measuring
            {
                profiler.setEnabled(profiling)
                profiler.setPipelineStatistics(pipelineStatistics)
            }

            // A new scene is extracted and uploaded, and a new environment baked, by the first jobs
            // of the next frame, or here when no frame runs them.
            var failure: String
            if changeColorLut
            {
                catch renderer.setColorLut(ref newColorLut) as error
                {
                    failure = Format.toString("cannot upload the color LUT. %", Errors.message(error))
                }
            }

            var work: ViewSceneWork
            if newScene
            {
                output.published.forgetReadbacks()
                output.published.forgetRecent()

                reportViewActivity(activity, .Upload)
                if replacingScene
                {
                    cookGeneration = resetViewCooks(activity)
                    output.imageLoads = {}
                    output.meshLoads  = {}
                    output.shaderBase = shaderCompiles(device).compiled
                }

                scene = Shared!{Scene}.create(#move deref newScene)
                Memory.delete(newScene)
                work.scene    = scene.get()
                work.sceneOwner = scene
                work.settings = uploadSettings
                work.cookGeneration = cookGeneration
                shownVariant  = NoVariant
            }

            work.cameraScene = scene.get()
            work.eye = request.camera.position()
            work.allViews = mirrored or not renderedViews.isEmpty()
            if variant != shownVariant
            {
                shownVariant = variant
                work.shown   = scene.get()
                work.variant = variant
            }

            // Bake the new environment, or go back to the studio.
            if relight
            {
                work.relight = true
                if newEnvironment.pixels.isEmpty()
                {
                    work.environment = Environment.studioImage()
                    work.options     = Renderer.StudioOptions
                }
                else
                {
                    work.environment = #move newEnvironment
                    work.extractSun  = extractSun
                }
            }

            if not requested
            {
                renderer.finishFrames()
                if not work.isDone()
                {
                    output.presenting.wait()
                    work.extract(ref worlds, profiler)
                    discard work.apply(ref renderer, view, vulkan, ref output.swappedPipelines)
                    servicing = servicing or (newScene != null and renderer.streamScheduler != null)
                }

                continue
            }

            output.hudState.updateModes(ref view.hud, request.settings)

            // The frame is held before it is rendered: rendering it may complete the frame before,
            // and it completes after that one.
            let frame      = output.hold(request, worlds.players.toSlice(), target, mirrored)
            frame.pickRegion = viewPickRegion(renderedViews.toSlice(), request.width, request.height)
            var overlapped, deviceLost = false
            if failure.isEmpty()
            {
                catch
                {
                    if request.width != width or request.height != height
                    {
                        // The frame still drawn and the device thread may read the old target.
                        // Forget it first: a failed creation must not leave it named.
                        renderer.finishFrames()
                        output.presenting.wait()
                        device.destroyTarget(target)
                        target = {}
                        width  = 0
                        height = 0
                        target = try device.createTarget({width: request.width, height: request.height})
                        width  = request.width
                        height = request.height
                    }

                    try output.published.notifier.start(ref view.wake, vulkan)
                    frame.target   = target
                    frame.readback = true
                    output.published.reserveReadback()

                    // A picking frame reads its picking target back at once, and a split frame is
                    // drawn before the next one prepares; another frame goes on meanwhile.
                    overlapped = not request.picking and renderedViews.isEmpty()
                    let completed: func||(maybe any) = func|view, vulkan, ref renderer, ref output|(failure: maybe any)
                    {
                        output.complete(view, ref renderer, vulkan, Errors.message(failure), failure and Gpu.isDeviceLoss(failure))
                    }

                    if not renderedViews.isEmpty()
                    {
                        renderer.finishFrames()
                        output.presenting.wait()
                        let world = worlds.nextWorld(ref renderer, mirrored, ref work)
                        work.extract(ref worlds, profiler)
                        worlds.prepare(view, ref renderer, mirrored, simulationTick: ref frame.request.simulationTick)
                        worlds.slots[worlds.slot].serial = request.serial
                        frame.request.originRevision = world.originRevision
                        if work.asksDevice()
                        {
                            failure = work.apply(ref renderer, view, vulkan, ref output.swappedPipelines)
                        }

                        let draw = RenderView{
                            camera: request.camera,
                            target: target,
                            settings: request.settings,
                            background: request.background,
                            waterBodies: scene.get()!.waterSurfaces.toSlice(),
                            waterTime: request.waterTime,
                            overlays: overlays.toSlice(),
                            simulationTick: frame.request.simulationTick,
                            frameRequest: request.serial}
                        try renderedViewsDevice.render(ref renderer, device, world, renderedViews.toSlice(), draw, hudOverlay,
                                              output.hudState.settings.visible or view.snapshot.isActive(), width, height, renderViewPivot)
                    }
                    else
                    {
                    try renderViewRequest(ref renderer,
                                          ref worlds,
                                          mirrored,
                                          view,
                                          target,
                                          scene.get()!.waterSurfaces.toSlice(),
                                          drawn.toSlice(),
                                          frame,
                                          overlapped ? completed : null,
                                          ref work,
                                          vulkan,
                                          ref output)
                    }
                } as error
                {
                    overlapped = false
                    deviceLost = Gpu.isDeviceLoss(error)
                    failure    = Format.toString("cannot render the scene: %", Errors.message(error))
                }
            }

            // What the scene asked of the renderer goes on when no frame ran it.
            if not deviceLost and not view.deviceFailed.isRaised() and not work.isDone()
            {
                renderer.finishFrames()
                work.extract(ref worlds, profiler)
                let unapplied = work.apply(ref renderer, view, vulkan, ref output.swappedPipelines)
                if failure.isEmpty()
                {
                    failure = unapplied
                }
            }

            // The world job of the frame has run: it applied what the hand-off carried.
            frame.worldHandoffs = worlds.received
            servicing = renderer.streamScheduler != null
            if not overlapped
            {
                // The frames before complete first, in order.
                renderer.finishFrames()
                output.complete(view, ref renderer, vulkan, failure, deviceLost)
            }
        }
    }
}
