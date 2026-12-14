#global public

using Core, Core.Math

// What the owner of a view last asked to see.
private struct FrameRequest
{
    camera:     OrbitCamera
    width:      u32
    height:     u32
    background: Vector4
    settings:   RenderSettings
    serial:     u64
    picking:    bool
}

private struct PickRequest
{
    serial: u64
    frame:  u64
    x, y:   u32
}

private struct PendingViewPick
{
    request: PickRequest
    result:  ViewPick
    ready:   bool
}

private struct RenderedViewFrame
{
    request: FrameRequest
    players: Array!{AnimationPlayer}
}

// Reports the render worker's progress and its latest error.
struct ViewStatus
{
    public
    {
        requestedFrame:   u64        // Most recent request serial, or zero before the first request.
        completedFrame:   u64        // Last request the worker finished, including failed requests.
        startupFailed:    bool       // Whether the renderer failed to open.
        failure:          String     // Startup or frame failure, or an empty string.
        drawnMeshRegions: u32        // Regional geometry draws in the completed frame, zero before a frame or on failure.
    }
}

// Counts resource preparation for the scene the worker is processing.
struct ViewCookStats
{
    public
    {
        shaders:     ViewCookCount     // Shader compilations absent from the cook cache.
        environment: ViewCookCount     // Environment bakes.
        meshes:      ViewCookCount     // Mesh level cooks.
        textures:    ViewCookCount     // Image level cooks.
        bc1:         u32               // Successful image cooks that selected BC1, excluding cache hits.
        bc5:         u32               // Successful image cooks that selected BC5, excluding cache hits.
    }
}

// A rendered GPU image handed from a [[Prism.View]] to its presenter.
struct SharedViewFrame
{
    public
    {
        slot:  u32     // Slot identifier, or zero when no frame is available.
        image: Pixel.ExternalImage     // New import handles, empty when the slot retains its image.
    }
}

// Work that started on a render or streaming thread since the last [[Prism.View.takeActivity]].
#[Swag.EnumFlags]
enum ViewActivity
{
    None        = 0      // No new work to report.
    Upload      = 1      // Preparing scene resources for rendering.
    Shaders     = 2      // Compiling shader source absent from the cook cache.
    Environment = 4      // Baking an environment absent from the cook cache.
    Meshes      = 8      // Cooking levels of a mesh.
    Textures    = 16     // Cooking levels of a texture.
}

internal struct ViewActivityLog
{
    mutex:   Swag.Mutex
    pending: ViewActivity
    hud:     maybe *DebugDraw.Hud     // Where the cooking is logged, while `logs` is set.
    logs:    bool = true     // Follows [[Prism.ViewHud]]: the HUD shows, with its log.
    bc1:     u32
    bc5:     u32
    cooks:   [4] ViewCookCount     // Per [[Prism.ViewCook]], since the scene was set.
}

internal func reportViewActivity(log: maybe *ViewActivityLog, activity: ViewActivity)
{
    if log
    {
        Sync.scopedLock(ref log.mutex)
        log.pending |= activity
    }
}

// Counts one cook event of `kind` and logs the counts of its kind on the HUD.
internal func reportViewCook(log: maybe *ViewActivityLog, kind: ViewCook, event: ViewCookEvent, format = TextureFormat.Rgba8)
{
    if not log
    {
        return
    }

    Sync.scopedLock(ref log.mutex)
    let count = ref log.cooks[cast(u32, kind)]
    switch event
    {
    case .Started:
        count.cooking += 1

    case .Finished:
        count.cooking -= Math.min(count.cooking, 1)
        count.cooked  += 1
        switch format
        {
        case .Bc1: log.bc1 += 1
        case .Bc5: log.bc5 += 1
        default:   break
        }

    case .Failed:
        count.cooking -= Math.min(count.cooking, 1)
        count.failed  += 1
    }

    if log.logs and log.hud
    {
        logViewCook(log.hud, kind, count)
    }
}

// Logs successful shader compilations since `base`. Cache hits are silent.
internal func reportViewShaders(log: *ViewActivityLog, compiled, base: u64)
{
    Sync.scopedLock(ref log.mutex)
    let count  = ref log.cooks[cast(u32, ViewCook.Shaders)]
    let cooked = cast(u32, compiled - base)
    if cooked == count.cooked
    {
        return
    }

    count.cooked = cooked
    if log.logs and log.hud
    {
        logViewCook(log.hud, .Shaders, count)
    }
}

// Forgets the counts of the previous scene.
internal func resetViewCooks(log: *ViewActivityLog)
{
    Sync.scopedLock(ref log.mutex)
    log.bc1 = 0
    log.bc5 = 0
    for index in log.cooks.count
    {
        log.cooks[index] = {}
    }
}

// Renders one scene on a dedicated thread with its own device, for a user interface.
//
// The owner hands over a scene with [[Prism.View.setScene]], asks for frames with
// [[Prism.View.request]], and collects them with [[Prism.View.takeFrame]] without ever waiting
// for the GPU. Only the latest request is drawn: a request made while a frame renders replaces
// any earlier one still waiting. The device lives on the view's thread, so the view never
// touches the graphics context of the caller. Call every method from one thread.
#[Swag.Opaque, Swag.NoCopy]
struct View
{
    thread:    Threading.Thread
    wake:      Sync.Event     // Signaled when the owner leaves work for the worker.
    ready:     Sync.Event     // Signaled when the worker started, or published a frame.
    pickReady: Sync.Event     // Signaled when the worker answered a pick request.
    activity:  ViewActivityLog
    screenSpaceLightingSupported: Swag.AtomicFlag     // Published by the device thread.
    mutex:     Swag.Mutex     // Guards every field below.

    startupFailed:    bool             // Terminal failure before the view could process requests.
    scene:            maybe *Scene     // Scene waiting to be uploaded, owned.
    wanted:           FrameRequest
    settings:         RenderSettings     // Settings of following requests.
    uploaded:         RenderSettings     // Settings the shown scene was uploaded with.
    sceneUploaded:    bool     // Whether a scene was taken for upload.
    overlays:         Array!{IRenderOverlay}
    overlaysSet:      bool            // Whether `overlays` changed since the worker last took them.
    players:          Array!{AnimationPlayer}     // Clips that pose the scene in following frames.
    playersSet:       bool            // Whether `players` changed since the worker last took them.
    environment:      Pixel.Image     // Radiance panorama waiting to be baked; empty for the studio.
    relight:          bool            // Whether `environment` changed since the worker last took it.
    requested:        bool
    serial:           u64
    sharedFrames:     bool
    fallbacks:        bool     // Whether the device draws with fallback shaders while others cook.
    sharedFrame:      SharedViewFrame
    sharedBusy:       [2] bool
    frame:            Pixel.Image
    picking:          PickingBuffer
    presentedFrame:   u64
    pickSerial:       u64
    picks:            Array!{PendingViewPick}
    frameSerial:      u64
    framePending:     bool
    drawnMeshRegions: u32
    failure:          String         // Why the device or the last frame failed.
    stats:            FrameStats     // Last frame the renderer measured.

    profiling: bool = true     // Whether following frames are measured.
    pipelineStatistics: bool

    hudSettings: ViewHud     // What the view tells over following frames.
    sceneAt:     u64         // Monotonic milliseconds when the last scene was handed over.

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
    func open(sharedFrames: bool = false, shaderFallbacks: bool = true)->*View fail
    {
        let result = try start(sharedFrames, shaderFallbacks)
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
    // With `sharedFrames`, requests prefer GPU images for [[Prism.View.takeSharedFrame]] and
    // fall back to [[Prism.View.takeFrame]] when the device cannot export them. With
    // `shaderFallbacks`, interactive frames omit draws whose material pipelines are still
    // cooking. The draws appear in later frames as the pipelines become available. Turn
    // `shaderFallbacks` off to wait for exact material shaders when a caller needs every draw.
    //
    // The returned view accepts scenes and frame requests immediately. Poll
    // [[Prism.View.frameFailure]] for problems opening the renderer or rendering the frame.
    // Fails if the view's thread cannot start. Release the returned view with [[Prism.View.close]].
    func start(sharedFrames: bool = false, shaderFallbacks: bool = true)->*View fail
    {
        let result = Memory.new!{View}()
        defer #fail Memory.delete(result)
        result.sharedFrames = sharedFrames
        result.fallbacks    = shaderFallbacks
        result.wake.init()
        result.ready.init()
        result.pickReady.init()
        try result.thread.init(ref worker, result)
        try result.thread.start()

        return result
    }

    // Stops the thread, releases the device, and deletes the view.
    // Waits for any work already running on the view's thread to finish.
    func close(view: *View)
    {
        view.thread.safeForceEnd()
        view.wake.signal()
        view.thread.wait()
        Memory.delete(view)
    }

    mtd opDrop()
    {
        .sharedFrame.image.close()
        if .scene
        {
            Memory.delete(.scene)
        }
    }

    // Hands `scene` to the view's thread, which uploads it before the next frame.
    mtd setScene(scene: #move Scene)
    {
        let owned = Memory.new!{Scene}()
        deref owned = #move scene

        Sync.scopedLock(ref .mutex)
        if .scene
        {
            Memory.delete(.scene)
        }

        .scene   = owned
        .sceneAt = Time.monotonicMilliseconds()
        .wake.signal()
    }

    // Asks for a frame of `width` by `height` pixels seen from `camera`, cleared to `background`.
    //
    // Returns at once with the serial number the frame will carry. `background` is a display color.
    #[Swag.Discardable]
    mtd request(camera: OrbitCamera, width, height: u32, background: Vector4)->u64
        => .request(camera, width, height, background, false)

    // Also captures a [[Prism.PickingBuffer]] when `picking` is true.
    //
    // Take it using the returned serial once the display frame has arrived.
    #[Swag.Discardable]
    mtd request(camera: OrbitCamera, width, height: u32, background: Vector4, picking: bool)->u64
    {
        Sync.scopedLock(ref .mutex)
        .serial    += 1
        .wanted    = {camera, Math.max(width, 1), Math.max(height, 1), background, .settings, .serial, picking}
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
    mtd uploadedSettings()->{settings: RenderSettings, valid: bool}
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

    // Sets the overlays drawn over the scene in the frames requested from now on.
    //
    // The view borrows each overlay until it is closed, and calls it only on its own thread: an
    // overlay must not change while the view may draw it. The view releases an overlay on its
    // device when a later call no longer lists it, and every overlay when it closes. Setting the
    // same list again allocates nothing.
    mtd setOverlays(overlays: [..] const IRenderOverlay)
    {
        Sync.scopedLock(ref .mutex)
        .overlays.clear()
        .overlays.add(overlays)
        .overlaysSet = true
    }

    // Poses the scene of the frames requested from now on with `players`, clips of the scene's
    // [[Prism.Scene.animations]] blended by weight; an empty list shows the rest pose.
    //
    // The players are copied as they are: the owner advances their time between requests, so
    // the pose follows its clock, and a paused player holds still. Setting players allocates
    // nothing once the list has held as many.
    mtd setAnimation(players: [..] const AnimationPlayer)
    {
        Sync.scopedLock(ref .mutex)
        .players.clear()
        .players.add(players)
        .playersSet = true
    }

    // Lights the frames requested from now on with the equirectangular radiance panorama `image`,
    // such as a decoded Radiance `.hdr` or OpenEXR file; an empty image goes back to the studio.
    //
    // The view bakes the panorama on its thread before the next frame. A panorama it cannot bake
    // leaves the current environment and fails that frame with the reason, as
    // [[Prism.Renderer.setEnvironment]] does. Panoramas baked before are recognized by content and
    // reused.
    mtd setEnvironment(image: #move Pixel.Image)
    {
        Sync.scopedLock(ref .mutex)
        .environment = #move image
        .relight     = true
        .wake.signal()
    }

    // Returns the newest frame rendered since the last call, or an empty image when there is none.
    mtd takeFrame()->Pixel.Image
    {
        Sync.scopedLock(ref .mutex)
        if not .framePending
        {
            return {}
        }

        .framePending = false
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
    mtd setPresentedFrame(serial: u64)
    {
        Sync.scopedLock(ref .mutex)
        .presentedFrame = serial
    }

    // Queues a pick at one output pixel and returns its request serial immediately.
    //
    // Coordinates start at the top left. Pass the presented request serial, or zero to pick
    // the latest completed frame at the time of the call. The view remembers recent frames,
    // including the one retained by [[Prism.View.setPresentedFrame]]. Geometry and textures use
    // their current residency. A pick does not present a frame or replace a view request.
    // Collect each request with [[Prism.View.takePick]] or release it with [[Prism.View.cancelPick]].
    mtd requestPick(x, y: u32, expectedFrame: u64 = 0)->u64
    {
        Sync.scopedLock(ref .mutex)
        .pickSerial += 1
        let frame = expectedFrame ? expectedFrame : .frameSerial
        var pick  = PendingViewPick{request: {.pickSerial, frame, x, y}}
        if not .frameSerial or .scene or .startupFailed
        {
            pick.result = {frameRequest: .frameSerial}
            pick.ready  = true
        }
        else if .frameSerial == frame and .failure.isEmpty() and .picking.size().width
        {
            pick.result = .picking.sample(x, y, frame, frame)
            pick.ready  = true
        }
        else
        {
            .wake.signal()
        }

        .picks.add(pick)
        return .pickSerial
    }

    // Takes the completed result of a [[Prism.View.requestPick]] without waiting.
    //
    // Returns false and leaves `result` alone while the request is pending or if the serial
    // is unknown. A completed result is consumed even when its frame was unavailable or its
    // pixel missed. A coordinate outside an available frame still reports the frame size.
    mtd takePick(serial: u64, result: *ViewPick)->bool
    {
        Sync.scopedLock(ref .mutex)
        for ref pick, index in .picks where pick.request.serial == serial and pick.ready
        {
            deref result = pick.result
            .picks.removeAtOrdered(index)
            return true
        }

        return false
    }

    // Releases a pending or completed pick without waiting for any work already running.
    mtd cancelPick(serial: u64)
    {
        Sync.scopedLock(ref .mutex)
        for pick, index in .picks where pick.request.serial == serial
        {
            .picks.removeAtOrdered(index)
            return
        }
    }

    // Requests a pick and waits for its result when the caller can block.
    //
    // Uses the same coordinates and frame selection as [[Prism.View.requestPick]]. An unavailable
    // frame, a replaced scene or a failed pick returns an unavailable result.
    mtd pickFrame(x, y: u32, expectedFrame: u64 = 0)->ViewPick
    {
        let serial = .requestPick(x, y, expectedFrame)
        var result: ViewPick
        while not .takePick(serial, ref result)
        {
            .pickReady.wait()
        }

        return result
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

    // Takes the next shared frame without waiting for the GPU.
    //
    // Import its handles if present, then acquire the slot texture with
    // [[Pixel.IRenderer.acquireExternalImage]]. A slot is not reused until returned with
    // [[Prism.View.releaseSharedFrame]]. If import fails, switch to [[Prism.View.useCpuFrames]]
    // or close the view. Close handles you have taken if you do not pass them to the importer.
    mtd takeSharedFrame()->SharedViewFrame
    {
        Sync.scopedLock(ref .mutex)
        let result = .sharedFrame
        .sharedFrame = {}
        if result.slot
        {
            .wake.signal()
        }

        return result
    }

    // Makes a slot available once the consumer has queued its release signal.
    //
    // The consumer must stop drawing the image until the slot is published again.
    mtd releaseSharedFrame(slot: u32)
    {
        if slot and slot <= .sharedBusy.count
        {
            Sync.scopedLock(ref .mutex)
            .sharedBusy[slot - 1] = false
            .wake.signal()
        }
    }

    // Selects CPU frames for future requests after the presenter cannot import a shared frame.
    mtd useCpuFrames()
    {
        Sync.scopedLock(ref .mutex)
        .sharedFrames = false
        .sharedFrame.image.close()
        .sharedFrame = {}
        .wake.signal()
    }

    // Returns a copy of the measures of the last frame whose GPU results came back.
    //
    // Callable from the thread that owns the view while frames render, for a user interface or a
    // benchmark. Besides the renderer's jobs, the view's thread marks `extract` and `upload` when
    // a scene arrives, `animation` when it poses the scene, and `readback`, the copy of a frame
    // for [[Prism.View.takeFrame]], which counts in the frame after it. Empty until a frame was
    // measured; see [[Prism.FrameStats]].
    mtd frameStats()->FrameStats
    {
        Sync.scopedLock(ref .mutex)
        var result: FrameStats
        result.copyFrom(ref .stats)
        return result
    }

    // Returns the worker's request serials and failure state in one snapshot.
    //
    // A completed request can be waiting for presentation in the host.
    mtd status()->ViewStatus
    {
        Sync.scopedLock(ref .mutex)
        return {requestedFrame: .serial, completedFrame: .frameSerial, startupFailed: .startupFailed,
                failure: .failure, drawnMeshRegions: .drawnMeshRegions}
    }

    // Reads resource preparation counters without clearing [[Prism.View.takeActivity]].
    //
    // The worker clears the counters when it begins uploading a new scene.
    mtd cookStats()->ViewCookStats
    {
        Sync.scopedLock(ref .activity.mutex)
        return {shaders: .activity.cooks[cast(u32, ViewCook.Shaders)],
                environment: .activity.cooks[cast(u32, ViewCook.Environment)],
                meshes: .activity.cooks[cast(u32, ViewCook.Meshes)],
                textures: .activity.cooks[cast(u32, ViewCook.Textures)],
                bc1: .activity.bc1, bc5: .activity.bc5}
    }

    // Returns the reason startup or the last requested frame failed, or an empty string.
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
            if .sharedFrames
            {
                fail Errors.BadParameterError{"a view using shared frames requires asynchronous requests"}
            }
        }

        let serial = .request(camera, width, height, background)
        while true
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

private impl View
{
    mtd failStartup(message: #move String)
    {
        Sync.scopedLock(ref .mutex)
        .failure       = #move message
        .startupFailed = true
        .ready.signal()
    }

    func worker(thread: *const Threading.Thread)
    {
        if thread.requestEnd.isRaised()
        {
            return
        }

        let view     = cast(*View, unwrap thread.userParam)
        let activity = ref view.activity
        let device   = catch openObservedDevice({shaderFallbacks: view.fallbacks},
                                                func|activity|() { reportViewActivity(activity, .Shaders) }) as error
        {
            view.failStartup(Format.toString("cannot open a graphics device: %", Errors.message(error)))
            return
        }

        defer closeDevice(device)
        if thread.requestEnd.isRaised()
        {
            return
        }

        let vulkan = assume cast(*VulkanDevice, device)

        var renderer = catch Renderer.create(device, {deferMaterialPipelines: view.fallbacks}) as error
        {
            view.failStartup(Format.toString("cannot prepare the 3D renderer: %", Errors.message(error)))
            return
        }

        // The view's own text draws after the owner's overlays, and is released with them.
        view.activity.hud = ref view.hud
        view.hudOverlay.addEmitter(ref view.hud)
        view.hudOverlay.clear()
        let hudOverlay: IRenderOverlay = ref view.hudOverlay
        var hudState:   ViewHudState
        var shaderBase = 0_u64     // Shader compilations before the scene was set.

        renderer.retainShadowAtlas = true
        renderer.activity          = activity
        renderer.baker.activity    = activity
        var swappedPipelines = 0_u32
        if ScreenSpaceLighting.supports(device.features())
        {
            view.screenSpaceLightingSupported.raise()
        }

        if view.fallbacks
        {
            let startupShaders = shaderCompileCount(device)
            if startupShaders
            {
                reportViewShaders(activity, startupShaders, 0)
            }
        }

        view.ready.signal()

        // The scene is kept for later updates; frames draw from the world extracted from it.
        var scene:         Scene
        var world:         RenderWorld
        var rig:           AnimationRig
        var pose:          AnimationInstance
        var players:       Array!{AnimationPlayer}
        var posed:         bool     // Whether the world holds the pose of `players`.
        var recent:        [3] RenderedViewFrame
        var latest:        u32
        var pickRequests:  Array!{PickRequest}
        var target:        TargetHandle
        var width, height: u32
        defer device.destroyTarget(target)
        var shared: [2] VulkanSharedTarget
        defer
        {
            for ref slot in shared
            {
                vulkan.destroySharedTarget(slot)
            }
        }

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

        while true
        {
            view.wake.wait()
            if thread.requestEnd.isRaised()
            {
                return
            }

            // Take the work out of the shared fields, then render without the lock.
            var newScene:       maybe *Scene
            var newEnvironment: Pixel.Image
            var request:        FrameRequest
            var requested = false
            var relight   = false
            var profiling = true
            var sharedSlot:     u32
            var uploadSettings: RenderSettings
            var pipelineStatistics = false
            scope
            {
                Sync.scopedLock(ref view.mutex)
                newScene       = view.scene
                view.scene     = null
                uploadSettings = view.settings
                request        = view.wanted
                pickRequests.clear()
                for pending in view.picks where not pending.ready
                {
                    pickRequests.add(pending.request)
                }

                requested         = view.requested
                hudState.settings = view.hudSettings

                pipelineStatistics = view.pipelineStatistics
                profiling = view.profiling or
                            pipelineStatistics or
                            (view.hudSettings.visible and view.hudSettings.frameRate)
                if newScene
                {
                    view.uploaded      = view.settings
                    view.sceneUploaded = true
                    hudState.sceneAt   = view.sceneAt
                }

                if requested and view.sharedFrames
                {
                    if not view.sharedFrame.slot
                    {
                        for busy, index in view.sharedBusy where not busy
                        {
                            sharedSlot = cast(u32, index + 1)
                            break
                        }
                    }

                    requested = sharedSlot != 0
                }

                if requested
                {
                    view.requested = false
                }

                if view.playersSet
                {
                    players.clear()
                    players.add(view.players.toSlice())
                    view.playersSet = false
                    posed = false
                }

                if view.relight
                {
                    newEnvironment = #move view.environment
                    relight        = true
                    view.relight   = false
                }

                if view.overlaysSet
                {
                    overlays.clear()
                    overlays.add(view.overlays.toSlice())
                    view.overlaysSet = false
                }
            }

            for pick in pickRequests
            {
                var result = ViewPick{frameRequest: recent[latest].request.serial}
                if not newScene
                {
                    for ref rendered in recent where rendered.request.serial == pick.frame
                    {
                        result = pickRenderedFrame(ref renderer, ref world, ref pose, ref posed, not scene.animations.isEmpty(), rendered, pick)
                        break
                    }
                }

                Sync.scopedLock(ref view.mutex)
                for ref pending in view.picks where pending.request.serial == pick.serial
                {
                    pending.result = result
                    pending.ready  = true
                    view.pickReady.signal()
                    break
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

            drawn.clear()
            drawn.add(overlays.toSlice())
            if hudState.settings.visible
            {
                drawn.add(hudOverlay)
            }

            let profiler = renderer.profiler()
            profiler.setEnabled(profiling)
            profiler.setPipelineStatistics(pipelineStatistics)

            var failure: String
            if newScene
            {
                for ref rendered in recent
                {
                    rendered.request.serial = 0
                }

                reportViewActivity(activity, .Upload)
                resetViewCooks(activity)
                shaderBase = shaderCompileCount(device)
                scene      = #move deref newScene
                Memory.delete(newScene)
                let extracting = profiler.beginJob("extract")
                world.extract(ref scene)
                profiler.endJob(extracting)

                let uploading = profiler.beginJob("upload")
                renderer.settings = uploadSettings
                catch renderer.upload(ref scene) as error
                {
                    failure = Format.toString("cannot upload the scene: %", Errors.message(error))
                }

                profiler.endJob(uploading)

                rig  = AnimationRig.create(ref scene)
                pose = AnimationInstance.create(ref rig)
                pose.bind(ref world)
                posed = false
            }

            // Bake the new environment, or go back to the studio.
            if relight
            {
                var options: EnvironmentOptions
                if newEnvironment.pixels.isEmpty()
                {
                    newEnvironment = Environment.studioImage()
                    options        = Renderer.StudioOptions
                }

                catch renderer.setEnvironment(newEnvironment, options) as error
                {
                    failure = Format.toString("cannot use the environment: %", Errors.message(error))
                }
            }

            // Pose the scene when its players changed; without players it takes its rest pose.
            if not posed
            {
                let animating = profiler.beginJob("animation")
                pose.players.clear()
                pose.players.add(players.toSlice())
                pose.evaluate(ref world)
                renderer.shadows.retainedViews = 0
                profiler.endJob(animating)
                posed = true
            }

            if not requested
            {
                continue
            }

            hudState.updateModes(ref view.hud, request.settings, players.toSlice())

            // A completed shader cook can replace a mask fallback between submissions.
            // Redraw its depth before trusting tiles produced by the previous pipeline.
            if view.fallbacks
            {
                let shaders = vulkan.stats()
                if shaders.pendingPipelines or shaders.swappedPipelines != swappedPipelines
                {
                    renderer.shadows.retainedViews = 0
                }

                swappedPipelines = shaders.swappedPipelines
            }

            var frame:       Pixel.Image
            var picking:     PickingBuffer
            var sharedFrame: SharedViewFrame
            if failure.isEmpty() and sharedSlot
            {
                let slot = ref shared[sharedSlot - 1]
                var export: Pixel.ExternalImage
                let desc = slot.target.isValid() ? expect device.targetDesc(slot.target) : TargetDesc{}
                if desc.width != request.width or desc.height != request.height
                {
                    vulkan.destroySharedTarget(slot)
                    catch
                    {
                        deref slot = try vulkan.createSharedTarget(request.width, request.height)
                        export     = try vulkan.exportSharedTarget(slot)
                    }
                    {
                        vulkan.destroySharedTarget(slot)
                        view.useCpuFrames()
                        sharedSlot = 0
                    }
                }
                else
                {
                    catch vulkan.transferSharedTarget(slot, false) as error
                    {
                        failure = Format.toString("cannot reclaim the scene image: %", Errors.message(error))
                    }
                }

                if sharedSlot and failure.isEmpty()
                {
                    catch
                    {
                        try renderViewRequest(ref renderer, ref world, slot.target, request, drawn.toSlice(), ref picking)
                        try vulkan.transferSharedTarget(slot, true)
                        sharedFrame = {sharedSlot, export}
                    } as error
                    {
                        export.close()
                        failure = Format.toString("cannot render the scene: %", Errors.message(error))
                    }
                }
            }

            if failure.isEmpty() and not sharedSlot
            {
                catch
                {
                    if request.width != width or request.height != height
                    {
                        // Forget the old target first: a failed creation must not leave it named.
                        device.destroyTarget(target)
                        target = {}
                        width  = 0
                        height = 0
                        target = try device.createTarget({width: request.width, height: request.height})
                        width  = request.width
                        height = request.height
                    }

                    try renderViewRequest(ref renderer, ref world, target, request, drawn.toSlice(), ref picking)
                    let reading = profiler.beginWait("readback")
                    frame = try device.readTarget(target)
                    profiler.endJob(reading)
                } as error
                {
                    failure = Format.toString("cannot render the scene: %", Errors.message(error))
                }
            }

            Sync.scopedLock(ref view.mutex)
            if failure.isEmpty()
            {
                // Keep the presented pose and the two newest submissions independently.
                var oldest = Swag.U64.Max
                for ref rendered, index in recent
                {
                    let serial = rendered.request.serial
                    if serial < oldest and (not serial or serial != view.presentedFrame)
                    {
                        latest = cast(u32, index)
                        oldest = serial
                    }
                }

                let rendered = ref recent[latest]
                rendered.request = request
                rendered.players.clear()
                rendered.players.add(players.toSlice())
            }

            if sharedFrame.slot
            {
                if view.sharedFrames
                {
                    view.sharedBusy[sharedFrame.slot - 1] = true
                    view.sharedFrame = sharedFrame
                }
                else
                {
                    sharedFrame.image.close()
                }
            }

            view.frame            = #move frame
            view.picking          = #move picking
            view.frameSerial      = request.serial
            view.framePending     = true
            view.failure          = #move failure
            view.drawnMeshRegions = view.failure.isEmpty() ? renderer.drawnRegions : 0
            if profiler.hasFrameStats()
            {
                view.stats.copyFrom(renderer.frameStats())
            }

            hudState.updateReadings(ref view.hud, ref view.stats, view.failure.isEmpty())
            reportViewShaders(activity, shaderCompileCount(device), shaderBase)

            view.ready.signal()
        }
    }
}

private func pickRenderedFrame(renderer: *Renderer, world: *RenderWorld, pose: *AnimationInstance, posed: *bool, animated: bool, rendered: *const RenderedViewFrame, pick: PickRequest)->ViewPick
{
    let request = ref rendered.request
    var result  = ViewPick{frameRequest: request.serial, width: request.width, height: request.height,
                           available: true, inBounds: pick.x < request.width and pick.y < request.height}
    if not result.inBounds
    {
        return result
    }

    if animated
    {
        pose.players.clear()
        pose.players.add(rendered.players.toSlice())
        pose.evaluate(world)
        deref posed = false
    }

    renderer.settings = request.settings
    result.surface    = catch renderer.pickPixel(world, request.camera, request.width, request.height, pick.x, pick.y)
    {
        result.available = false
        result.inBounds  = false
        return result
    }

    result.hit = result.surface.isValid()
    return result
}

// Renders the same view to a shared or local target, publishing its optional editor snapshot.
private func renderViewRequest(renderer: *Renderer, world: *const RenderWorld, target: TargetHandle, request: FrameRequest, overlays: [..] const IRenderOverlay, picking: *PickingBuffer) fail
{
    renderer.settings = request.settings
    if request.picking
    {
        deref picking = try renderer.renderPicking(world, request.camera, target, request.background, overlays)
    }
    else
    {
        try renderer.render(world, request.camera, target, request.background, overlays)
    }
}
