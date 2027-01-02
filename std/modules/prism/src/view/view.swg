#global public

using Core, Core.Math, Swag

// What the owner of a view last asked to see.
internal struct FrameRequest
{
    camera:        OrbitCamera
    width:         u32
    height:        u32
    background:    Vector4
    settings:      RenderSettings
    serial:        u64
    picking:       bool
    waterTime:     f64
    sceneRevision: u64     // Scene selected when the rendering thread takes the request.
    requestedAt:   u64     // Monotonic tick when the owner handed over this request.
    originRevision: u64     // Origin of the world prepared for this request.
    simulationTick: SimulationTick
}

// Software Vulkan performs both the shader JIT and rendering on the host. For an
// interactive view, keep the raster lighting and avoid the traced-lighting passes.
internal func softwareInteractiveSettings(settings: RenderSettings)->RenderSettings
{
    var result = settings
    result.globalIllumination.enabled      = false
    result.emissiveLights                  = false
    result.tracedReflections.enabled       = false
    result.shadows.traced.enabled          = false
    result.screenSpace.diffuse.finalGather = .Off
    return result
}

internal struct PickRequest
{
    serial:        u64
    frame:         u64
    x, y:          u32
    sceneRevision: u64
}

#[Swag.NoCopy]
private struct BlockingViewPick
{
    mutex:  Swag.Mutex
    ready:  Sync.Event
    result: ViewPick
}

private impl BlockingViewPick
{
    mtd publish(result: ViewPick)
    {
        Sync.scopedLock(ref .mutex)
        .result = result
        .ready.signal()
    }
}

private struct PendingViewPick
{
    request:    PickRequest
    completion: maybe *BlockingViewPick
    previous:   u64     // Links use the slot index plus one, with zero at either end.
    next:       u64     // Free slots also use this link.
}

private struct CompletedViewPick
{
    sceneRevision: u64
    result:        ViewPick
}

internal struct RenderedViewFrame
{
    request:    FrameRequest
    players:    Array!{AnimationPlayer}
    mirrored:   bool
    pickRegion: ViewPickRegion
}

// Renders one scene on a dedicated thread with its own device, for a user interface.
//
// The owner hands over a scene with [[Prism.View.setScene]], asks for frames with
// [[Prism.View.request]], and collects them with [[Prism.View.takeFrame]] without ever waiting
// for the GPU. Only the latest request is drawn: a request made while a frame renders replaces
// any earlier one still waiting. The device lives on the view's own threads, so the view never
// touches the graphics context of the caller. Call every method from one thread.
//
// The view's thread runs the task graph of each frame, whose jobs that use the device run on a
// device thread of the view, a [[Swag.Executor]]. Once a frame is submitted, the device thread
// copies it into a readback buffer while the view's thread takes the next request and starts the
// jobs of the next frame that do not use the device. When another request waits, the frame is
// read and published once the next frame is submitted, so that the next frame records while the
// GPU still runs this one.
//
// A frame draws a [[Prism.RenderWorld]]. By default the view extracts it from its scene and
// poses it with the players of [[Prism.View.setAnimation]]. A program whose own thread changes
// the scene every frame keeps the world itself and hands its changes over through a
// [[Prism.WorldHandoff]] attached with [[Prism.View.attachWorld]]. Either way, bringing the world
// up to date is the first job of the frame's task graph, before culling, sorting and recording.
#[Swag.Opaque, Swag.NoCopy, Swag.ReflectPublic]
struct View
{
    thread:            Threading.Thread
    borrowed:          maybe *BorrowedView
    deviceThread:      Swag.Executor     // Runs the device jobs of the frames and reads them back.
    wake:              Sync.Event        // Signaled when the owner leaves work for the worker.
    ready:             Sync.Event        // Signaled when the worker started, or published a frame.
    activity:          ViewActivityLog
    snapshot:          ProfileSnapshot
    screenSpaceLightingSupported: Swag.AtomicFlag     // Published by the device thread.
    shaderMutex:       Swag.Mutex                     // Guards `shaderDevice`.
    shaderDevice:      maybe *VulkanDevice            // The device that draws the view, while it is open.
    firstPresentation: Swag.AtomicFlag                // The presenter has drawn a frame from this device.
    handoffMutex:      Swag.Mutex                     // Guards `handoff`; the worker holds it while it receives.
    handoff:           maybe *WorldHandoff            // Where frames take their world from; null to extract it from the scene.

    // Set before the worker starts opening an owned device.
    adapterId:             Guid128
    preferredCoreFeatures: Gpu.VulkanCoreRequirements

    mutex:             Swag.Mutex                     // Guards every field below.

    startupFailed:    bool                // Terminal failure before the view could process requests.
    startupFailure:   ViewStartupFailure
    startupValidation: Gpu.VulkanValidationReport
    negotiatedDevice: ViewDeviceProfile
    scene:            maybe *Scene        // Scene waiting to be uploaded, owned.
    sceneRevision:    u64                 // Changes when the owner replaces the scene.
    variant:          u32 = NoVariant     // Material variant of the following frames.
    wanted:           FrameRequest
    sceneVolumes:     Array!{MeteringVolume}
    sceneMetering:    AutoExposure
    sceneFog:         VolumetricFogSettings
    settings:         RenderSettings = HighQualitySettings     // Settings of following requests, those of `High` until [[Prism.View.setRenderSettings]].
    uploaded:         RenderSettings     // Settings the shown scene was uploaded with.
    sceneUploaded:    bool     // Whether a scene was taken for upload.
    overlays:         Array!{IRenderOverlay}
    overlaysSet:      bool            // Whether `overlays` changed since the worker last took them.
    renderOverlaysVisible: bool = true // Whether overlays are drawn over the unsplit view.
    players:          Array!{AnimationPlayer}     // Clips that pose the scene in following frames.
    renderViews:      Array!{RenderViewConfig}            // Camera renders in the output, empty when it draws one view.
    renderViewsSet:   bool                                // Whether the rendered views changed since the worker last took them.
    renderViewPivot:  f32                                 // Distance of the point the derived cameras turn around, or zero.
    playersSet:       bool            // Whether `players` changed since the worker last took them.
    environment:      Pixel.Image     // Radiance panorama waiting to be baked; empty for the studio.
    extractSun:       bool
    relight:          bool            // Whether `environment` changed since the worker last took it.
    colorLut:         ColorLut        // Table waiting to be uploaded on the render thread.
    colorLutSet:      bool            // Whether the next rendered frame changes its table.
    requested:        bool
    serial:           u64
    replacedRequests: u64
    lastReplacedFrame: u64
    fallbacks:        bool     // Whether the device draws with fallback shaders while others cook.
    frame:            Pixel.Image
    picking:          PickingBuffer
    presentedFrame:   u64
    presentedAt:      u64
    pickSerial:       u64
    picks:            Array!{PendingViewPick}
    pickSlots:        HashTable!{u64, u64}          // Pending serial to slot index plus one.
    pickResults:      HashTable!{u64, CompletedViewPick}
    firstPick:        u64                          // Pending requests remain in publication order.
    lastPick:         u64
    freePick:         u64
    frameSerial:      u64
    completedTiming:  ViewCompletionTiming
    completedOriginRevision: u64
    completedSimulationTick: SimulationTick
    skippedReadbacks: u64
    lastSkippedReadbackFrame: u64
    replacedUnreadFrames: u64
    lastReplacedUnreadFrame: u64
    framePending:     bool
    deviceFailed:     Swag.AtomicFlag       // Terminal loss observed by the view or its device executor.
    deviceLossFrame:  u64
    deviceLossObservedAt: u64
    drawnMeshRegions: u32
    resolution:       ViewResolution          // Sizes of the completed frame.
    worldHandoffs:    u64                     // Hand-offs applied up to the completed frame.
    failure:          String                  // Why the device or the last frame failed.
    stats:            FrameStats              // Last frame the renderer measured.
    memory:           RendererMemory          // Memory of the device and the streaming budgets when the last frame completed.
    budgetWarnings:   Array!{ViewWarning}     // Budgets the frames exceed, from the last frame completed.
    warningsRevision: u64                     // Revision of the warnings `budgetWarnings` holds.
    virtualShadows:   VirtualShadowStats      // Counters of the virtual shadow maps when the last frame completed.

    profiling: bool = true     // Whether following frames are measured.
    pipelineStatistics: bool

    hudSettings:    ViewHud        // What the view tells over following frames.
    qualityName:    String         // Shown after the times of the frames.
    badges:         ViewBadges     // What the owner set with [[Prism.View.setBadges]].
    badgesRevision: u64            // Changes with `badges`.

    hud:        DebugDraw.Hud         // The text the view tells over its frames; any thread writes it.
    hudOverlay: DebugDraw.Overlay     // Draws `hud`, after the owner's overlays.
}

impl View
{
    // Returns and clears the kinds of work that started since the last call.
    //
    // Several jobs of the same kind are reported together. Poll independently of frame
    // availability to observe work that is holding up the first image.
    mtd takeActivity()->ViewActivity
    {
        Sync.scopedLock(ref .activity.mutex)
        let result = .activity.pending
        .activity.pending = .None
        return result
    }

    // Starts the view's thread and waits for its device and renderer to open.
    //
    // See [[Prism.View.start]] for the options and for starting without waiting. Fails and
    // releases the view if its thread cannot start or its renderer cannot open.
    func open(shaderFallbacks: bool = true, adapterId: Guid128 = {}, preferredCoreFeatures: Gpu.VulkanCoreRequirements = .None)->*View fail
    {
        let result = try start(shaderFallbacks, adapterId, preferredCoreFeatures)
        defer #fail close(result)
        result.ready.wait()
        let failure = result.frameFailure()
        if not failure.isEmpty()
        {
            fail Swag.SystemError{Errors.mkString(failure)}
        }

        return result
    }

    // Starts opening a view in the background and returns without waiting for its renderer.
    //
    // With `shaderFallbacks`, interactive frames use a shared neutral material on resident meshes
    // until their specialized pipelines are available. Interactive
    // views on software Vulkan also use raster lighting to keep requests responsive. Turn
    // `shaderFallbacks` off to wait for exact material shaders and use all requested lighting.
    //
    // Supply an exact Vulkan UUID from [[Gpu.VulkanDevice.adapters]] in `adapterId`. With a zero
    // UUID, the device uses automatic selection. An unavailable or incompatible UUID fails
    // startup. Use `preferredCoreFeatures` to rank compatible adapters during automatic selection.
    // The ranking follows [[Gpu.VulkanDeviceOptions.preferredCoreFeatures]].
    //
    // The returned view accepts scenes and frame requests immediately. Poll [[Prism.View.status]]
    // for startup details or [[Prism.View.frameFailure]] for the latest error message.
    // Read [[Prism.View.startupValidationReport]] for the validation messages from initialization.
    // Fails if the view's thread cannot start. Release the returned view with [[Prism.View.close]].
    func start(shaderFallbacks: bool = true, adapterId: Guid128 = {}, preferredCoreFeatures: Gpu.VulkanCoreRequirements = .None)->*View fail
    {
        let result = Memory.new!{View}()
        defer #fail Memory.delete(result)
        result.fallbacks             = shaderFallbacks
        result.adapterId             = adapterId
        result.preferredCoreFeatures = preferredCoreFeatures
        result.wake.init()
        result.ready.init()
        try result.thread.init(ref worker, result)
        try result.thread.start()

        return result
    }

    // Stops the thread, releases the device, and deletes the view.
    // Waits for any work already running on the view's thread to finish.
    func close(view: *View)
        where ends view
    {
        view.detachWorld()
        discard view.snapshot.stop()

        // The profiler's names remain valid until the snapshot has written its frame data.
        view.snapshot.wait()
        if let borrowed = view.borrowed
        {
            view.setShaderDevice(null)
            borrowed.close()
            Memory.delete(borrowed)
        }
        else
        {
            view.thread.safeForceEnd()
            view.wake.signal()
            view.thread.wait()
        }

        scope
        {
            Sync.scopedLock(ref view.mutex)
            var slot = view.firstPick
            while slot
            {
                let pick = ref view.picks[slot - 1]
                pick.completion?.publish({frameRequest: pick.request.frame})
                slot = pick.next
            }
        }

        Memory.delete(view)
    }

    mtd opDrop()
    {
        if .scene
        {
            Memory.delete(.scene)
        }
    }

    // Hands `scene` to the view's thread, which uploads it before the next frame.
    //
    // Decoded images use neutral textures until background preparation finishes. When texture
    // cooking is enabled, that preparation includes their mip chains.
    // File-backed images stream their levels as the view needs them.
    //
    // Expires the view's picking snapshots and pending picks for the previous scene.
    mtd setScene(scene: #move Scene)
        where ends any Scene
    {
        let owned = Memory.new!{Scene}()
        deref owned = #move scene

        Sync.scopedLock(ref .mutex)
        if .scene
        {
            Memory.delete(.scene)
        }

        .sceneVolumes  = #move owned.meteringVolumes
        .sceneMetering = owned.metering
        .sceneFog      = owned.fog
        .scene         = owned
        .sceneRevision += 1
        .picking       = {}
        .variant       = NoVariant
        .wake.signal()
    }

    // Draws the frames requested from now on with material variant `variant` of the scene last
    // given to [[Prism.View.setScene]], an index in its [[Prism.Scene.variants]], or with its own
    // materials for `NoVariant`, as a new scene does.
    //
    // Geometry and textures stay as they are. A variant the scene does not have fails the next
    // frame.
    mtd setVariant(variant: u32)
    {
        Sync.scopedLock(ref .mutex)
        .variant = variant
    }

    // Returns the material variant of the frames requested from now on, or `NoVariant`.
    mtd currentVariant()->u32
    {
        Sync.scopedLock(ref .mutex)
        return .variant
    }

    // Asks for a frame of `width` by `height` pixels seen from `camera`, cleared to `background`.
    //
    // Returns the request serial at once. A later request replaces a pending request before it
    // starts rendering. [[Prism.View.status]] counts these replacements and reports the last
    // replaced serial. A completed frame carries the serial of its request. `background` is a
    // display color. After a startup failure or device loss, a new request immediately
    // completes with that failure and zero completion timestamps.
    #[Swag.Discardable]
    mtd request(camera: OrbitCamera, width, height: u32, background: Vector4)->u64
        => .request(camera, width, height, background, false)

    // Also captures a [[Prism.PickingBuffer]] when `picking` is true.
    //
    // Take it using the returned serial once the display frame has arrived. `waterTime` gives
    // the animation time shared by water and material shaders in seconds and must be finite at shader precision.
    #[Swag.Discardable]
    mtd request(camera: OrbitCamera, width, height: u32, background: Vector4, picking: bool, waterTime: f64 = 0)->u64
    {
        var replaced, replacement, replacedRequestedAt, replacementTicks: u64
        var retired: ProfileRequestRetirement
        var reason:  ProfileRetirementReason
        // Write the trace after releasing the request lock.
        defer
        {
            if replaced
            {
                .snapshot.recordReplacement(replaced, replacement, replacementTicks, replacedRequestedAt)
            }

            if retired.request
            {
                .snapshot.recordRequestRetirement(reason, retired)
            }
        }

        Sync.scopedLock(ref .mutex)
        .serial += 1
        if .startupFailed or .deviceFailed.isRaised()
        {
            if .snapshot.isRecording()
            {
                retired = {.serial, Time.monotonicTicks()}
                reason  = .startupFailed ? .StartupFailure : .DeviceLoss
            }

            .frameSerial             = .serial
            .completedTiming         = {}
            .completedOriginRevision = 0
            .completedSimulationTick = {}
            return .serial
        }

        let requestedAt = Time.monotonicTicks()
        if .requested
        {
            .replacedRequests += 1
            .lastReplacedFrame = .wanted.serial
            if .snapshot.isRecording()
            {
                replaced            = .wanted.serial
                replacement         = .serial
                replacedRequestedAt = .wanted.requestedAt
                replacementTicks    = requestedAt
            }
        }

        .wanted = {camera, Math.max(width, 1), Math.max(height, 1), background, .settings, .serial, picking, waterTime,
                   requestedAt: requestedAt}
        let metering = .settings.autoExposure.enabled and not camera.metering.fixed
        if .sceneMetering.enabled or not .sceneVolumes.isEmpty() or
           camera.metering.overrideGrade or
           (metering and (camera.metering.overrideRange or camera.metering.rangeWeights != Vector2.Zero or camera.metering.compensation != 0))
        {
            var meter = .sceneMetering
            if not meter.enabled
            {
                meter = {minEv100: .settings.autoExposure.minEv100, maxEv100: .settings.autoExposure.maxEv100}
            }

            for ref volume in .sceneVolumes
            {
                blendMetering(ref meter, volume, camera.position())
            }

            if camera.metering.overrideGrade
            {
                let grade = ref camera.metering.grade
                meter.colorGain        = grade.colorGain
                meter.colorPower       = grade.colorPower
                meter.saturation       = grade.saturation
                meter.shadowGain       = grade.shadowGain
                meter.shadowPower      = grade.shadowPower
                meter.shadowSaturation = grade.shadowSaturation
                meter.shadowRange      = grade.shadowRange
                meter.filmCurve        = grade.filmCurve
                meter.localContrast    = grade.localContrast
            }

            if metering
            {
                if camera.metering.overrideRange
                {
                    meter.minEv100 = camera.metering.minEv100
                    meter.maxEv100 = camera.metering.maxEv100
                }
                else if camera.metering.rangeWeights != Vector2.Zero
                {
                    meter.minEv100 = Math.lerp(meter.minEv100, camera.metering.minEv100, camera.metering.rangeWeights.x)
                    meter.maxEv100 = Math.lerp(meter.maxEv100, camera.metering.maxEv100, camera.metering.rangeWeights.y)
                    meter.maxEv100 = Math.max(meter.minEv100, meter.maxEv100)
                }

                .wanted.settings.autoExposure.minEv100     = meter.minEv100
                .wanted.settings.autoExposure.maxEv100     = meter.maxEv100
                .wanted.settings.autoExposure.compensation += meter.compensation + camera.metering.compensation
                if meter.localContrast.z > 0
                {
                    .wanted.settings.autoExposure.localContrast = meter.localContrast
                }
            }

            .wanted.settings.autoExposure.colorGain  *= meter.colorGain
            .wanted.settings.autoExposure.saturation *= meter.saturation
            .wanted.settings.autoExposure.colorPower *= meter.colorPower

            if meter.shadowRange > 0
            {
                .wanted.settings.autoExposure.shadowRange = meter.shadowRange
                .wanted.settings.autoExposure.shadowSaturation = meter.shadowSaturation * .settings.autoExposure.shadowSaturation
                .wanted.settings.autoExposure.shadowGain  = meter.shadowGain * .settings.autoExposure.colorGain
                .wanted.settings.autoExposure.shadowPower = meter.shadowPower * .settings.autoExposure.colorPower
            }

            if meter.filmCurve.x > 0
            {
                .wanted.settings.autoExposure.filmCurve = meter.filmCurve
            }
        }

        if camera.metering.fixed and not .settings.isNeutral()
        {
            let cameraExposure = Exposure.fromEv100(camera.metering.minEv100).compensated(camera.metering.compensation)
            .wanted.settings.exposure.scale *= cameraExposure.scale
            .wanted.settings.autoExposure.enabled = false
        }

        if .sceneFog.density > 0 and .settings.volumetricFog.density == 0
        {
            .wanted.settings.volumetricFog.density       = .sceneFog.density
            .wanted.settings.volumetricFog.baseHeight    = .sceneFog.baseHeight
            .wanted.settings.volumetricFog.heightFalloff = .sceneFog.heightFalloff
            .wanted.settings.volumetricFog.albedo        = .sceneFog.albedo
            .wanted.settings.volumetricFog.anisotropy    = .sceneFog.anisotropy
            .wanted.settings.volumetricFog.maxDistance   = .sceneFog.maxDistance
            .wanted.settings.volumetricFog.horizon       = .sceneFog.horizon
            .wanted.settings.volumetricFog.noiseStrength = .sceneFog.noiseStrength
            .wanted.settings.volumetricFog.inscattering  = .sceneFog.inscattering
        }

        .requested = true
        .wake.signal()
        return .serial
    }

    // Reports whether this view's device can compute [[Prism.ScreenSpaceSettings]].
    // Returns false while the device is opening.
    mtd const supportsScreenSpaceLighting()->bool => .screenSpaceLightingSupported.isRaised()

    // Returns the settings the shown scene was uploaded with, and whether a scene was handed over.
    //
    // Settings marked [[Prism.AppliesOnLoad]] keep these values until the next scene is uploaded.
    mtd uploadedSettings()->struct {settings: RenderSettings, valid: bool}
    {
        Sync.scopedLock(ref .mutex)
        return {.uploaded, .sceneUploaded}
    }

    // Sets the rendering options for following scenes and frame requests.
    // Set tracing options before handing over the scene so its upload builds the traced geometry.
    mtd setRenderSettings(settings: RenderSettings)
    {
        Sync.scopedLock(ref .mutex)
        .settings = settings
    }

    // Queues a table for the next requested frame. An empty table clears the current look.
    // If upload fails, the view keeps the previous table and reports the failed frame.
    mtd setColorLut(lut: #move ColorLut)
    {
        Sync.scopedLock(ref .mutex)
        .colorLut    = #move lut
        .colorLutSet = true
    }

    // Sets the overlays drawn over the scene in the frames requested from now on.
    //
    // The view borrows each overlay until it is closed, and calls it only on its own thread: an
    // overlay must not change while the view may draw it. The view releases an overlay on its
    // device when a later call no longer lists it, and every overlay when it closes. Setting the
    // same list again allocates nothing.
    mtd setOverlays(overlays: [..] const IRenderOverlay)
        where ends .overlays
    {
        Sync.scopedLock(ref .mutex)
        .overlays.clear()
        .overlays.add(overlays)
        .overlaysSet = true
        .renderOverlaysVisible = true
        for ref renderedView in .renderViews
        {
            renderedView.overlaysVisible = true
        }
    }

    // Poses the scene of the frames requested from now on with `players`, clips of the scene's
    // [[Prism.Scene.animations]] blended by weight; an empty list shows the rest pose.
    //
    // The players are copied as they are: the owner advances their time between requests, so
    // the pose follows its clock, and a paused player holds still. Setting players allocates
    // nothing once the list has held as many.
    mtd setAnimation(players: [..] const AnimationPlayer)
        where ends .players
    {
        Sync.scopedLock(ref .mutex)
        .players.clear()
        .players.add(players)
        .playersSet = true
    }

    // Draws the frames requested from now on from the world that `handoff` carries, instead of
    // the one the view extracts from its scene and poses with its players.
    //
    // The thread that changes the scene keeps a [[Prism.RenderWorld]] extracted from the scene
    // given to [[Prism.View.setScene]], changes it, and calls [[Prism.WorldHandoff.publish]] after
    // each of its frames, at its own pace. Each frame of the view first applies what was published
    // since the frame before, as the first job of its graph, so no lock stands between that thread
    // and the renderer: a frame draws one published state as a whole, never an earlier one than
    // the frame before. Players set with [[Prism.View.setAnimation]] wait until the hand-off is
    // detached. A pick reads the requested frame's world while its slot is retained.
    //
    // The view borrows `handoff` until [[Prism.View.detachWorld]] or [[Prism.View.close]]. A
    // hand-off feeds one view; attaching another one starts from its next whole copy.
    mtd attachWorld(handoff: *WorldHandoff)
        where .handoff keeps handoff
    {
        Sync.scopedLock(ref .handoffMutex)
        if let previous = .handoff where previous != handoff
        {
            previous.cancelDelivery()
        }

        handoff.resumeDelivery()
        .handoff = handoff
    }

    // Goes back to the world the view extracts from its scene, for the frames requested from now
    // on.
    //
    // Once this returns, the view no longer reads the hand-off. A producer blocked in
    // [[Prism.WorldHandoff.deliver]] is woken with cancellation. Wait for that producer before
    // releasing the hand-off. Reattaching resumes from the remaining packets.
    mtd detachWorld()
    {
        Sync.scopedLock(ref .handoffMutex)
        if let handoff = .handoff
        {
            handoff.cancelDelivery()
        }

        .handoff = null
    }

    // Lights the frames requested from now on with the equirectangular radiance panorama `image`,
    // such as a decoded Radiance `.hdr` or OpenEXR file; an empty image goes back to the studio.
    // The image can also be a cubemap, as [[Prism.Environment.cubePanorama]] describes it.
    //
    // The view bakes the panorama on its thread before the next frame. A panorama it cannot bake
    // leaves the current environment and fails that frame with the reason, as
    // [[Prism.Renderer.setEnvironment]] does. Panoramas baked before are recognized by content and
    // reused. With `extractSun`, a dominant HDR source lights the scene separately and casts shadows.
    mtd setEnvironment(image: #move Pixel.Image, extractSun = false)
    {
        Sync.scopedLock(ref .mutex)
        .environment = #move image
        .extractSun  = extractSun
        .relight     = true
        .wake.signal()
    }

    // Returns the newest frame rendered since the last call, or an empty image when there is none.
    //
    // The optional outputs receive that image's request serial, coordinate origin revision and
    // published simulation tick. An empty image clears the outputs. An unspecified origin is zero,
    // and an unspecified tick has `known` false. Tick zero can identify a simulation step.
    // [[Prism.View.status]] counts unread images replaced when a newer frame result arrives.
    mtd takeFrame(serial: maybe *u64 = null, originRevision: maybe *u64 = null,
                  simulationTick: maybe *SimulationTick = null)->Pixel.Image
    {
        var takenRequest, takenAt: u64
        defer if takenAt
        {
            .snapshot.recordTake(takenRequest, takenAt)
        }

        Sync.scopedLock(ref .mutex)
        if serial
        {
            deref serial = .framePending ? .frameSerial : 0
        }

        if originRevision
        {
            deref originRevision = .framePending ? .completedOriginRevision : 0
        }

        if simulationTick
        {
            deref simulationTick = .framePending ? .completedSimulationTick : SimulationTick{}
        }

        if not .framePending
        {
            return {}
        }

        .framePending = false
        if .snapshot.isRecording()
        {
            takenRequest = .frameSerial
            takenAt      = Time.monotonicTicks()
        }

        return #move .frame
    }

    // Samples the newest completed picking snapshot still owned by the view.
    //
    // Coordinates are in output pixels. Pass an expected request serial to detect a stale
    // snapshot, or zero to use the latest one. A consumed or failed frame has no snapshot.
    mtd pick(x, y: u32, expectedFrame: u64 = 0)->ViewPick
    {
        Sync.scopedLock(ref .mutex)
        if not .failure.isEmpty()
        {
            return {frameRequest: .frameSerial}
        }

        return .picking.sample(x, y, .frameSerial, expectedFrame)
    }

    // Retains the camera and pose of the frame the client is presenting for later picks.
    //
    // Pass the serial of a newly displayed frame, or zero to release the previous frame.
    // The serial must still be recent when first supplied. A new scene releases the old pose.
    // [[Prism.View.status]] records when the presenter first supplied the current serial.
    // An active profiling capture records each changed nonzero serial and its host notification time.
    mtd setPresentedFrame(serial: u64)
    {
        var presentedAt: u64
        scope
        {
            Sync.scopedLock(ref .mutex)
            if serial != .presentedFrame
            {
                presentedAt     = serial ? Time.monotonicTicks() : 0
                .presentedFrame = serial
                .presentedAt    = presentedAt
            }

            if serial and not .firstPresentation.isRaised()
            {
                .firstPresentation.raise()
            }
        }

        if presentedAt
        {
            .snapshot.recordPresentation(serial, presentedAt)
        }
    }

    // Queues a pick at one output pixel and returns its request serial immediately.
    //
    // Coordinates start at the top left. Pass the presented request serial, or zero to pick
    // the latest completed frame at the time of the call. The view remembers recent frames,
    // including the one retained by [[Prism.View.setPresentedFrame]]. For a frame drawn from a
    // hand-off, a deferred pick returns unavailable once a newer frame reuses its world slot.
    // Geometry and textures use their current residency. A pick does not present a frame or
    // replace a view request. The result identifies the requested frame even if it is
    // unavailable, including after a scene replacement or device loss.
    // Collect each request with [[Prism.View.takePick]] or release it with [[Prism.View.cancelPick]].
    mtd requestPick(x, y: u32, expectedFrame: u64 = 0)->u64
        where ends .picks
        where ends .pickSlots
        where ends .pickResults
    {
        return .queuePick(x, y, expectedFrame, null)
    }

    private mtd queuePick(x, y: u32, expectedFrame: u64, completion: maybe *BlockingViewPick)->u64
        where ends .picks
        where ends .pickSlots
        where ends .pickResults
        where me keeps completion
    {
        Sync.scopedLock(ref .mutex)
        .pickSerial += 1
        let frame      = expectedFrame ? expectedFrame : .frameSerial
        let request    = PickRequest{.pickSerial, frame, x, y, .sceneRevision}
        if .deviceFailed.isRaised() or not .frameSerial or .scene or .startupFailed
        {
            .finishPick({request, completion}, {})
        }
        else if .frameSerial == frame and .failure.isEmpty() and .picking.size().width
        {
            .finishPick({request, completion}, .picking.sample(x, y, frame, frame))
        }
        else if completion and .borrowed and .borrowed.owner == Env.Process.currentThreadId()
        {
            // The thread that would service this pick is the one asking to wait.
            .finishPick({request, completion}, {})
        }
        else
        {
            .appendPick(request, completion)
            .wake.signal()
        }

        return request.serial
    }

    // Adds a pending request, reusing an empty slot before growing the array.
    private mtd appendPick(request: PickRequest, completion: maybe *BlockingViewPick)
        where ends .picks
        where ends .pickSlots
        where me keeps completion
    {
        let slot = .freePick ? .freePick : .picks.count + 1
        let pick = PendingViewPick{request, completion, previous: .lastPick}
        if .freePick
        {
            .freePick        = .picks[slot - 1].next
            .picks[slot - 1] = pick
        }
        else
        {
            .picks.add(pick)
        }

        if .lastPick
        {
            .picks[.lastPick - 1].next = slot
        }
        else
        {
            .firstPick = slot
        }

        .lastPick = slot
        discard .pickSlots.add(request.serial, slot)
    }

    // Unlinks a pending request without moving any other request. The caller holds the view mutex.
    private mtd removePick(slot: u64)->PendingViewPick
    {
        let pick = .picks[slot - 1]
        if pick.previous
        {
            .picks[pick.previous - 1].next = pick.next
        }
        else
        {
            .firstPick = pick.next
        }

        if pick.next
        {
            .picks[pick.next - 1].previous = pick.previous
        }
        else
        {
            .lastPick = pick.previous
        }

        .pickSlots.remove(pick.request.serial)
        .picks[slot - 1] = {next: .freePick}
        .freePick        = slot
        return pick
    }

    // Completes a pick with the view mutex held.
    private mtd finishPick(pick: PendingViewPick, result: ViewPick)
        where ends .pickResults
    {
        var resolved          = result
        resolved.frameRequest = pick.request.frame
        if let completion = pick.completion
        {
            completion.publish(resolved)
        }
        else
        {
            discard .pickResults.add(pick.request.serial, {pick.request.sceneRevision, resolved})
        }
    }

    // Rechecks a staged pick before recording it or reading its completed copy.
    // A pick that belongs to a replaced scene completes as unavailable.
    internal mtd admitPendingPick(serial: u64)->bool
    {
        Sync.scopedLock(ref .mutex)
        if let entry = .pickSlots.tryFind(serial)
        {
            let slot = entry.value
            if .picks[slot - 1].request.sceneRevision == .sceneRevision
            {
                return true
            }

            .finishPick(.removePick(slot), {})
        }

        return false
    }

    // Copies pending requests in publication order, with the view mutex held.
    internal mtd const collectPendingPicks(after, through: u64, requests: [..] PickRequest)->u64
    {
        if after >= through
        {
            return 0
        }

        // Refill after the previous piece. It may have finished or been cancelled meanwhile.
        var slot = .firstPick
        if let previous = .pickSlots.tryFind(after)
        {
            slot = .picks[previous.value - 1].next
        }

        var count: u64
        while slot and count < requests.count
        {
            let pick = ref .picks[slot - 1]
            if pick.request.serial > through
            {
                break
            }

            if pick.request.serial > after
            {
                requests[count] = pick.request
                count += 1
            }

            slot = pick.next
        }

        return count
    }

    // Delivers the result to the blocking caller for this serial, or keeps it for polling.
    internal mtd publishPick(serial: u64, result: ViewPick)
    {
        Sync.scopedLock(ref .mutex)
        if let entry = .pickSlots.tryFind(serial)
        {
            let pick     = .removePick(entry.value)
            let resolved = pick.request.sceneRevision == .sceneRevision ? result : ViewPick{}
            .finishPick(pick, resolved)
        }
    }

    // Takes the completed result of a [[Prism.View.requestPick]] without waiting.
    //
    // Returns false and leaves `result` alone while the request is pending or if the serial
    // is unknown. A completed result is consumed even when its frame was unavailable or its
    // pixel missed. A scene replacement makes an unconsumed result unavailable. A coordinate
    // outside an available frame still reports the frame size.
    mtd takePick(serial: u64, result: *ViewPick)->bool
    {
        Sync.scopedLock(ref .mutex)
        let entry = .pickResults.tryFind(serial)
        if not entry
        {
            return false
        }

        let pick = ref entry.value
        if pick.sceneRevision == .sceneRevision
        {
            deref result = pick.result
        }
        else
        {
            deref result = {frameRequest: pick.result.frameRequest}
        }

        .pickResults.remove(serial)
        return true
    }

    // Releases a pending or completed pick without waiting for any work already running.
    //
    // Returns true if this call removed the request. Returns false for unknown, consumed
    // and already cancelled serials.
    #[Swag.Discardable]
    mtd cancelPick(serial: u64)->bool
    {
        Sync.scopedLock(ref .mutex)
        if let entry = .pickSlots.tryFind(serial)
        {
            let pick = .removePick(entry.value)
            pick.completion?.publish({frameRequest: pick.request.frame})
            return true
        }

        if .pickResults.contains(serial)
        {
            .pickResults.remove(serial)
            return true
        }

        return false
    }

    // Requests a pick and waits for its result when the caller can block.
    //
    // Uses the same coordinates and frame selection as [[Prism.View.requestPick]]. An unavailable
    // frame, a replaced scene or a failed pick returns an unavailable result. A borrowed view's
    // owner gets an unavailable result for a pixel it would have to render again. Queue that pick
    // with [[Prism.View.requestPick]] and service it with [[Prism.View.drawBorrowedRequest]].
    mtd pickFrame(x, y: u32, expectedFrame: u64 = 0)->ViewPick
        where ends .picks
        where ends .pickSlots
        where ends .pickResults
    {
        var completion: BlockingViewPick
        completion.ready.init()
        discard .queuePick(x, y, expectedFrame, ref completion)
        completion.ready.wait()
        Sync.scopedLock(ref completion.mutex)
        return completion.result
    }

    // Takes the completed picking snapshot for `serial`, or an empty buffer if it is unavailable.
    //
    // Does not wait. A later completed request replaces an untaken snapshot.
    mtd takePickingFrame(serial: u64)->PickingBuffer
    {
        Sync.scopedLock(ref .mutex)
        if .frameSerial != serial or not .failure.isEmpty()
        {
            return {}
        }

        return #move .picking
    }

    // Returns a copy of the latest published frame timings.
    //
    // Callable from the thread that owns the view while frames render, for a user interface or a
    // benchmark. Besides the renderer's jobs, the view's thread marks `extract` and `upload` when
    // a scene arrives, `animation` when it poses the scene, `receive` when it applies an attached
    // [[Prism.WorldHandoff]], and `copy readback pixels`, the CPU copy of a completed image
    // for [[Prism.View.takeFrame]]. Empty until a frame was measured; see
    // [[Prism.FrameStats]].
    mtd frameStats()->FrameStats
    {
        Sync.scopedLock(ref .mutex)
        var result: FrameStats
        result.copyFrom(ref .stats)
        return result
    }

    // Returns the negotiated Vulkan device profile of this view.
    //
    // The returned snapshot owns its data. A background startup reports `opened` as false
    // until the device and renderer are ready. The profile remains available after device loss.
    mtd deviceProfile()->ViewDeviceProfile
    {
        Sync.scopedLock(ref .mutex)
        return .negotiatedDevice
    }

    // Returns an owned copy of the Vulkan validation diagnostics from an owned view's startup.
    //
    // Set `SWAG_PRISM_VALIDATION=1` to enable validation. The view publishes the report with
    // its negotiated device profile or its startup failure.
    mtd startupValidationReport()->Gpu.VulkanValidationReport
    {
        Sync.scopedLock(ref .mutex)
        return .startupValidation
    }

    // Returns an owned path to the saved loss archive of the view's Vulkan device.
    //
    // Available for an owned or borrowed view. Returns an empty string until a device is
    // associated with the view and [[Gpu.VulkanDevice.deviceLossReportPath]] has a saved path.
    // This call can wait for an in-progress loss report to be saved.
    mtd deviceLossReportPath()->String
    {
        Sync.scopedLock(ref .shaderMutex)
        if let device = .shaderDevice
        {
            return device.deviceLossReportPath()
        }

        return {}
    }

    // Returns the worker's request serials and failure state in one snapshot.
    //
    // A completed request can be waiting for presentation in the host.
    mtd status()->ViewStatus
    {
        Sync.scopedLock(ref .mutex)
        let queue = .borrowed ? .borrowed.exchange.queueStatus() : ViewTargetQueueStatus{}
        return {requestedFrame: .serial, pendingFrame: .requested ? .wanted.serial : 0,
                completedFrame: .frameSerial, startupFailed: .startupFailed, startupFailure: .startupFailure,
                failure: .failure, drawnMeshRegions: .drawnMeshRegions, worldHandoffs: .worldHandoffs,
                resolution: .resolution, completedTiming: .completedTiming, completedOriginRevision: .completedOriginRevision,
                completedSimulationTick: .completedSimulationTick,
                deviceLost: .deviceFailed.isRaised(), deviceLossFrame: .deviceLossFrame,
                deviceLossObservedAt: .deviceLossObservedAt,
                replacedRequests: .replacedRequests, lastReplacedFrame: .lastReplacedFrame,
                skippedReadbacks: .skippedReadbacks, lastSkippedReadbackFrame: .lastSkippedReadbackFrame,
                replacedUnreadFrames: .replacedUnreadFrames, lastReplacedUnreadFrame: .lastReplacedUnreadFrame,
                borrowedFrameOffers: queue.offered, heldBorrowedFrames: queue.held,
                skippedBorrowedFrames: queue.skipped, lastSkippedBorrowedFrame: queue.lastSkippedSerial,
                presentedFrame: .presentedFrame, presentedAt: .presentedAt}
    }

    // Reads resource preparation counters without clearing [[Prism.View.takeActivity]].
    //
    // The worker clears the counters when it begins uploading a new scene.
    mtd cookStats()->ViewCookStats
    {
        Sync.scopedLock(ref .activity.mutex)
        let pipelines    = .activity.cooks[cast(u32, ViewCook.Pipelines)]
        let pipelineName = String.from(.activity.activePipeline())
        return {shaders: .activity.cooks[cast(u32, ViewCook.Shaders)],
                environment: .activity.cooks[cast(u32, ViewCook.Environment)],
                meshes: .activity.cooks[cast(u32, ViewCook.Meshes)],
                textures: .activity.cooks[cast(u32, ViewCook.Textures)],
                pipelines: pipelines, pipelineName: pipelineName, accelerationRestored: .activity.accelerationRestored,
                bc1: .activity.bc1, bc5: .activity.bc5, cache: .activity.cache,
                loading: .activity.streaming}
    }

    // Draws with the shader files of Prism as soon as they are saved, in place of those of the program, which goes on.
    //
    // `folder` is the one of the module, `std/modules/prism`. An empty one is the folder that the program was built from. Every
    // view of the same device follows the files. A mistake is shown over the image, which keeps the former shaders. Fails when
    // the folder has no shader file, when the view has no device yet, or when its device does not compile shaders.
    mtd watchShaders(folder: string = "") fail
    {
        Sync.scopedLock(ref .shaderMutex)
        let device = .shaderDevice
        if not device
        {
            fail Errors.BadParameterError{"the view has no graphics device yet"}
        }

        if folder.count
        {
            try device.watchShaders(folder)
            return
        }

        try device.watchShaders(moduleFolder())
    }

    // Stops to follow the shader files ([[Prism.View.watchShaders]]). The view keeps the shaders that it has.
    mtd unwatchShaders()
    {
        Sync.scopedLock(ref .shaderMutex)
        .shaderDevice?.unwatchShaders()
    }

    // Returns what the device of the view did of the shader files that it watches ([[Prism.View.watchShaders]]).
    //
    // With `rescan`, reads the files first, for a folder whose changes the system does not report. The next frame drawn starts
    // to build the pipelines of the changed ones.
    mtd shaderReload(rescan: bool = false)->ShaderReloadStatus
    {
        Sync.scopedLock(ref .shaderMutex)
        if let device = .shaderDevice
        {
            if rescan
            {
                device.rescanShaders()
            }

            return device.shaderReload()
        }

        return {}
    }

    // Returns the memory of the device, and what the streamed geometry and images hold against
    // their budgets, when the last frame completed. Empty until a frame completed.
    mtd memoryReport()->RendererMemory
    {
        Sync.scopedLock(ref .mutex)
        return .memory
    }

    // Returns the important budgets the frames exceed, as the last frame completed found them.
    //
    // A warning stays a moment after its budget clears, as the HUD shows it
    // ([[Prism.ViewHud.warnings]]), and lists whether or not the HUD shows it.
    mtd warnings()->Array!{ViewWarning}
    {
        Sync.scopedLock(ref .mutex)
        return .budgetWarnings
    }

    // Keeps what the last frame completed found of the memory and of the budgets it exceeds.
    internal mtd publishMemory(memory: RendererMemory, budgets: *const ViewWarnings)
    {
        Sync.scopedLock(ref .mutex)
        .memory = memory
        if .warningsRevision != budgets.revision
        {
            .budgetWarnings   = budgets.list()
            .warningsRevision = budgets.revision
        }
    }

    // Returns the counters of the virtual shadow maps of the last frame completed.
    //
    // Zero until a frame completed, and for a frame that shadowed its directional lights through
    // cascades; see [[Prism.Renderer.virtualShadowStats]].
    mtd virtualShadowStats()->VirtualShadowStats
    {
        Sync.scopedLock(ref .mutex)
        return .virtualShadows
    }

    // Keeps the counters of the virtual shadow maps of the last frame completed.
    internal mtd publishVirtualShadows(stats: VirtualShadowStats)
    {
        Sync.scopedLock(ref .mutex)
        .virtualShadows = stats
    }

    // Returns the latest startup, frame or terminal device error, or an empty string.
    mtd frameFailure()->String
    {
        Sync.scopedLock(ref .mutex)
        return .failure
    }

    // Turns the measuring of the frames requested from now on on or off; it is on when the view
    // opens. The frame-rate HUD also enables measuring while it is visible.
    // See [[Prism.FrameProfiler.setEnabled]].
    mtd setProfiling(enabled: bool)
    {
        Sync.scopedLock(ref .mutex)
        .profiling = enabled
    }

    // Turns per-pass pipeline statistics on or off for subsequent frame requests.
    //
    // Enabling the counters also enables timing for those frames. See
    // [[Prism.FrameProfiler.setPipelineStatistics]] for support and timing effects.
    mtd setPipelineStatistics(enabled: bool)
    {
        Sync.scopedLock(ref .mutex)
        .pipelineStatistics = enabled
    }

    // Requests a frame and waits for it, for callers that can block.
    //
    // Fails with the renderer's message when the frame cannot be drawn.
    mtd render(camera: OrbitCamera, width, height: u32, background: Vector4)->Pixel.Image fail
    {
        scope
        {
            Sync.scopedLock(ref .mutex)
            if .borrowed
            {
                fail Errors.BadParameterError{"a borrowed view requires asynchronous requests"}
            }
        }

        let serial = .request(camera, width, height, background)
        for
        {
            scope
            {
                Sync.scopedLock(ref .mutex)
                if .startupFailed or (.frameSerial >= serial and not .failure.isEmpty())
                {
                    fail Swag.SystemError{Errors.mkString(.failure)}
                }

                if .frameSerial >= serial
                {
                    .framePending = false
                    return #move .frame
                }
            }

            .ready.wait()
        }

        unreachable
    }
}

internal impl View
{
    mtd recordDeviceProfile(device: *const VulkanDevice, validation: #move Gpu.VulkanValidationReport = {})
    {
        var profile = ViewDeviceProfile.capture(device)
        Sync.scopedLock(ref .mutex)
        .negotiatedDevice  = #move profile
        .startupValidation = #move validation
    }

    // Remembers the device whose shaders the view can follow, or forgets it before it closes.
    mtd setShaderDevice(device: maybe *VulkanDevice)
        where .shaderDevice keeps device
        where ends .shaderDevice
    {
        Sync.scopedLock(ref .shaderMutex)
        .shaderDevice = device
    }
}

// Returns the folder of the module that the program was built from.
private func moduleFolder()->String
{
    var folder = String.from(Path.directoryName(#curlocation.fileName) orelse "")
    while folder.length and (Path.fileName(folder) orelse "") != "src"
    {
        folder = String.from(Path.directoryName(folder) orelse "")
    }

    return folder
}

// Reports whether the shader cooks of `vulkan` may have replaced a fallback pipeline since the
// last call, which keeps the count of pipelines it swapped in `swapped`.
internal func fallbacksChanged(vulkan: *VulkanDevice, swapped: *u32)->bool
{
    let shaders = vulkan.stats()
    let changed = shaders.pendingPipelines != 0 or shaders.swappedPipelines != deref swapped
    deref swapped = shaders.swappedPipelines
    return changed
}

private func blendMetering(meter: *AutoExposure, volume: *const MeteringVolume, eye: Vector3)
{
    let weight = volume.weightAt(eye)
    if weight <= 0
    {
        return
    }

    let local = volume.metering
    meter.minEv100     += (local.minEv100 - meter.minEv100) * weight
    meter.maxEv100     += (local.maxEv100 - meter.maxEv100) * weight
    meter.compensation += (local.compensation - meter.compensation) * weight
    meter.colorGain    += (local.colorGain - meter.colorGain) * weight
    meter.saturation   += (local.saturation - meter.saturation) * weight
    meter.colorPower   += (local.colorPower - meter.colorPower) * weight
    if local.localContrast.z > 0
    {
        meter.localContrast += (local.localContrast - meter.localContrast) * weight
    }

    meter.shadowRange += (local.shadowRange - meter.shadowRange) * weight
    meter.shadowSaturation += (local.shadowSaturation - meter.shadowSaturation) * weight
    meter.shadowGain  += (local.shadowGain - meter.shadowGain) * weight
    meter.shadowPower += (local.shadowPower - meter.shadowPower) * weight
    if local.filmCurve.x > 0
    {
        meter.filmCurve += (local.filmCurve - meter.filmCurve) * weight
    }
}
