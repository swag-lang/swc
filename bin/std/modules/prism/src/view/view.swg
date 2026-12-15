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
        drawnMeshRegions: u32        // Cluster draws of dense primitives in the completed frame, zero before a frame or on failure.
        worldHandoffs:    u64        // Hand-offs from attached [[Prism.WorldHandoff]] values applied up to the completed frame.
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
    group:   ViewPrepareGroup      // The log group of the work, while it lasts.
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
    case .Queued:
        count.queued += 1

    case .Started:
        count.queued  -= Math.min(count.queued, 1)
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
        logViewCooks(log.hud, ref log.group, log.cooks)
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
        logViewCooks(log.hud, ref log.group, log.cooks)
    }
}

// Forgets the cooks still queued once the streaming has nothing left to read or decode: their
// requests were released before they began.
internal func settleViewCooks(log: *ViewActivityLog, streamingIdle: bool)
{
    if not streamingIdle
    {
        return
    }

    Sync.scopedLock(ref log.mutex)
    var dropped = false
    for ref count in log.cooks where count.queued
    {
        count.queued = 0
        dropped      = true
    }

    if dropped and log.logs and log.hud
    {
        logViewCooks(log.hud, ref log.group, log.cooks)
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

    log.group.reset(log.hud)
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
    thread:       Threading.Thread
    deviceThread: Swag.Executor     // Runs the device jobs of the frames and reads them back.
    wake:         Sync.Event        // Signaled when the owner leaves work for the worker.
    ready:        Sync.Event        // Signaled when the worker started, or published a frame.
    pickReady:    Sync.Event        // Signaled when the worker answered a pick request.
    activity:     ViewActivityLog
    screenSpaceLightingSupported: Swag.AtomicFlag     // Published by the device thread.
    handoffMutex: Swag.Mutex     // Guards `handoff`; the worker holds it while it receives.
    handoff:      maybe *WorldHandoff     // Where frames take their world from; null to extract it from the scene.
    mutex:        Swag.Mutex     // Guards every field below.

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
    worldHandoffs:    u64            // Hand-offs applied up to the completed frame.
    failure:          String         // Why the device or the last frame failed.
    stats:            FrameStats     // Last frame the renderer measured.

    profiling: bool = true     // Whether following frames are measured.
    pipelineStatistics: bool

    hudSettings:    ViewHud        // What the view tells over following frames.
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

        .scene = owned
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

    // Draws the frames requested from now on from the world that `handoff` carries, instead of
    // the one the view extracts from its scene and poses with its players.
    //
    // The thread that changes the scene keeps a [[Prism.RenderWorld]] extracted from the scene
    // given to [[Prism.View.setScene]], changes it, and calls [[Prism.WorldHandoff.publish]] after
    // each of its frames, at its own pace. Each frame of the view first applies what was published
    // since the frame before, as the first job of its graph, so no lock stands between that thread
    // and the renderer: a frame draws one published state as a whole, never an earlier one than
    // the frame before. Players set with [[Prism.View.setAnimation]] wait until the hand-off is
    // detached, and picks read the world of the latest frame.
    //
    // The view borrows `handoff` until [[Prism.View.detachWorld]] or [[Prism.View.close]]. A
    // hand-off feeds one view; attaching another one starts from its next whole copy.
    mtd attachWorld(handoff: *WorldHandoff)
    {
        Sync.scopedLock(ref .handoffMutex)
        .handoff = handoff
    }

    // Goes back to the world the view extracts from its scene, for the frames requested from now
    // on.
    //
    // Once this returns, the view no longer reads the hand-off it had, which may be released.
    // Attaching the same hand-off again resumes from what the view had received.
    mtd detachWorld()
    {
        Sync.scopedLock(ref .handoffMutex)
        .handoff = null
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
    // a scene arrives, `animation` when it poses the scene, `receive` when it applies an attached
    // [[Prism.WorldHandoff]], and `readback`, the copy of a frame for [[Prism.View.takeFrame]],
    // which counts in the frame after it. Empty until a frame was measured; see
    // [[Prism.FrameStats]].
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
                failure: .failure, drawnMeshRegions: .drawnMeshRegions, worldHandoffs: .worldHandoffs}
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
    // Reports whether the owner asked for a frame that the view's thread has not taken yet.
    mtd hasRequest()->bool
    {
        Sync.scopedLock(ref .mutex)
        return .requested
    }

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

        renderer.retainShadowAtlas = true
        renderer.activity          = activity
        renderer.baker.activity    = activity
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

        // The scene is kept for later updates; frames draw from the world extracted from it, or
        // from the one an attached hand-off carries.
        var scene:         Scene
        var worlds:        ViewWorlds
        var output:        ViewOutput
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

        // The device thread runs the device jobs of every frame, then copies the frame into a
        // readback buffer and publishes it once the GPU completes it. A frame drawn into the
        // view's own target returns from the renderer once this thread has run its jobs: while the
        // device thread and the pool record and submit its passes, this thread takes the next
        // request and prepares the next frame, which completes this one before its own device jobs
        // start. This thread uses the device itself only once the frames are complete and the
        // device thread is done (`presenting`), so the device is used by one thread at a time.
        view.deviceThread.start()
        defer view.deviceThread.close()
        renderer.deviceThread = ref view.deviceThread
        defer
        {
            // A frame still drawn borrows the target, the overlays and `output`.
            renderer.finishFrames()
            output.presenting.wait()
            output.published.readback.release(device)
        }

        // A completed shader cook can replace a mask fallback between submissions. Redraw its depth
        // before trusting tiles produced by the previous pipeline.
        if view.fallbacks and fallbacksChanged(vulkan, ref output.swappedPipelines)
        {
            renderer.dropRetainedShadows = true
        }

        while true
        {
            // A frame still drawn completes before the thread sleeps, unless a request waits: the
            // next frame then completes it before its own passes are drawn.
            if renderer.hasFrameInFlight() and not view.hasRequest()
            {
                renderer.finishFrames()
            }

            view.wake.wait()
            if thread.requestEnd.isRaised()
            {
                return
            }

            // Take the work out of the shared fields, then render without the lock.
            var newScene:       maybe *Scene
            var newEnvironment: Pixel.Image
            var request:        FrameRequest
            var requested          = false
            var relight            = false
            var profiling          = true
            var sharedSlot:     u32
            var uploadSettings: RenderSettings
            var pipelineStatistics = false
            var mirrored           = false
            var newOverlays        = false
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

                requested = view.requested
                output.hudState.settings = view.hudSettings
                if output.hudState.ownerRevision != view.badgesRevision
                {
                    output.hudState.owner         = view.badges
                    output.hudState.ownerRevision = view.badgesRevision
                }

                pipelineStatistics = view.pipelineStatistics
                profiling = view.profiling or
                            pipelineStatistics or
                            (view.hudSettings.visible and view.hudSettings.frameRate)
                if newScene
                {
                    view.uploaded      = view.settings
                    view.sceneUploaded = true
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
                    worlds.players.clear()
                    worlds.players.add(view.players.toSlice())
                    view.playersSet = false
                    worlds.posed    = false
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
            if pickRequests.count or newScene or relight or newOverlays or sharedSlot or measuring
            {
                renderer.finishFrames()
                output.presenting.wait()
            }

            for pick in pickRequests
            {
                let published = ref output.published
                var result    = ViewPick{frameRequest: published.recent[published.latest].request.serial}
                if not newScene
                {
                    for ref rendered in published.recent where rendered.request.serial == pick.frame
                    {
                        result = pickRenderedFrame(ref renderer, ref worlds, mirrored, not scene.animations.isEmpty(), rendered, pick)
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
            if output.hudState.settings.visible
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
            var work:    ViewSceneWork
            if newScene
            {
                for ref rendered in output.published.recent
                {
                    rendered.request.serial = 0
                }

                reportViewActivity(activity, .Upload)
                resetViewCooks(activity)
                output.shaderBase = shaderCompileCount(device)
                scene = #move deref newScene
                Memory.delete(newScene)
                work.scene    = ref scene
                work.settings = uploadSettings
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
                }
            }

            if not requested
            {
                work.extract(ref worlds, profiler)
                discard work.apply(ref renderer, view, vulkan, ref output.swappedPipelines)

                // No next frame comes to publish the frame whose copy waits: publish it now.
                renderer.finishFrames()
                if output.published.waiting
                {
                    output.presenting.wait()
                    let published = ref output.published
                    output.presenting.submit(func|view, profiler, device, published|()
                    {
                        published.publishWaiting(view, device, profiler)
                    },
                                             executor: ref view.deviceThread)
                }

                continue
            }

            output.hudState.updateModes(ref view.hud, request.settings)

            // The frame is held before it is rendered: rendering it may complete the frame before,
            // and it completes after that one.
            let frame      = output.hold(request, worlds.players.toSlice(), target)
            var sharedFrame: SharedViewFrame
            var overlapped = false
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
                        try renderViewRequest(ref renderer, ref worlds, mirrored, view, slot.target, request, drawn.toSlice(), ref frame.picking, null, ref work, vulkan, ref output)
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

                    frame.target   = target
                    frame.readback = true

                    // A picking frame reads its picking target back at once; another frame goes on
                    // while the next one prepares.
                    overlapped = not request.picking
                    let completed: func||(string) = func|view, vulkan, ref renderer, ref output|(failure: string) { output.complete(view, ref renderer, vulkan, failure) }
                    try renderViewRequest(ref renderer, ref worlds, mirrored, view, target, request, drawn.toSlice(), ref frame.picking, overlapped ? completed : null, ref work, vulkan, ref output)
                } as error
                {
                    overlapped     = false
                    frame.readback = false
                    failure        = Format.toString("cannot render the scene: %", Errors.message(error))
                }
            }

            // What the scene asked of the renderer goes on when no frame ran it.
            if not work.isDone()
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
            frame.sharedFrame   = sharedFrame
            if not overlapped
            {
                // The frames before complete first, in order.
                renderer.finishFrames()
                output.complete(view, ref renderer, vulkan, failure)
            }
        }
    }
}

// Reports whether the shader cooks of `vulkan` may have replaced a fallback pipeline since the
// last call, which keeps the count of pipelines it swapped in `swapped`.
private func fallbacksChanged(vulkan: *VulkanDevice, swapped: *u32)->bool
{
    let shaders = vulkan.stats()
    let changed = shaders.pendingPipelines != 0 or shaders.swappedPipelines != deref swapped
    deref swapped = shaders.swappedPipelines
    return changed
}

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

private impl ViewPublisher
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
private struct ViewOutput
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

private impl ViewOutput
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
            .worldHandoffs    = frame.worldHandoffs
            .hasStats         = profiler.hasFrameStats()
            if .hasStats
            {
                .stats.copyFrom(renderer.frameStats())
            }
        }

        .hudState.updateReadings(ref view.hud, ref record.stats, record.failure.isEmpty())
        reportViewShaders(ref view.activity, shaderCompileCount(renderer.device), .shaderBase)
        settleViewCooks(ref view.activity, streamingIdle(renderer))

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

private func pickRenderedFrame(renderer: *Renderer, worlds: *ViewWorlds, mirrored: bool, animated: bool, rendered: *const RenderedViewFrame, pick: PickRequest)->ViewPick
{
    let request = ref rendered.request
    var result  = ViewPick{frameRequest: request.serial, width: request.width, height: request.height,
                           available: true, inBounds: pick.x < request.width and pick.y < request.height}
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
    result.surface    = catch renderer.pickPixel(worlds.world(mirrored), request.camera, request.width, request.height, pick.x, pick.y)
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
private func renderViewRequest(renderer: *Renderer, worlds: *ViewWorlds, mirrored: bool, view: *View, target: TargetHandle, request: FrameRequest, overlays: [..] const IRenderOverlay, picking: *PickingBuffer, completed: maybe func||(string), work: *ViewSceneWork, vulkan: *VulkanDevice, output: *ViewOutput) fail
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

    let frame = RenderView{camera: request.camera, target: target, settings: request.settings, background: request.background, overlays: overlays}
    if request.picking
    {
        deref picking = try renderer.renderPickingPrepared(world, prepare, frame, prepareScene)
    }
    else
    {
        try renderer.renderPrepared(world, prepare, frame, completed, prepareScene)
    }
}

// What a new scene and a new environment ask of the renderer of a [[Prism.View]] before the next
// frame: the extraction of the scene, which the frame runs in its world job, and its upload and
// the environment's bake, which the frame runs as a job of the device beside it. What no frame
// ran, the view's thread runs in place.
private struct ViewSceneWork
{
    scene:       maybe *const Scene     // The scene to extract and upload, or null.
    settings:    RenderSettings         // The settings `scene` uploads with.
    environment: Pixel.Image            // The environment to bake, when `relight`.
    options:     EnvironmentOptions
    relight:     bool
    extracted:   bool     // Whether `scene` was extracted.
    applied:     bool     // Whether the upload and the bake ran.
}

private impl ViewSceneWork
{
    // Reports whether the upload or the bake has yet to run.
    mtd const asksDevice()->bool => (.scene != null or .relight) and not .applied

    // Reports whether everything asked has run.
    mtd const isDone()->bool => not .asksDevice() and (.scene == null or .extracted)

    // Extracts the new scene, if any, into the world `worlds` poses.
    mtd extract(worlds: *ViewWorlds, profiler: *FrameProfiler)
    {
        let scene = .scene
        if not scene or .extracted
        {
            return
        }

        let extracting = profiler.beginJob("extract")
        worlds.extracted.extract(scene)
        profiler.endJob(extracting)
        worlds.rig  = AnimationRig.create(scene)
        worlds.pose = AnimationInstance.create(ref worlds.rig)
        worlds.pose.bind(ref worlds.extracted)
        worlds.posed = false
        .extracted   = true
    }

    // Uploads the new scene and bakes the new environment, once no frame reads what they replace,
    // and returns why they failed, or an empty string.
    mtd apply(renderer: *Renderer, view: *View, vulkan: *VulkanDevice, swappedPipelines: *u32)->String
    {
        .applied = true
        var result: #returntype
        if let scene = .scene
        {
            let uploading = renderer.profiler().beginJob("upload")
            renderer.settings = .settings
            catch renderer.uploadScene(scene) as error
            {
                result = Format.toString("cannot upload the scene: %", Errors.message(error))
            }

            renderer.profiler().endJob(uploading)
        }

        if .relight
        {
            let baking = renderer.profiler().beginJob("environment")
            catch renderer.useEnvironment(.environment, .options) as error
            {
                result = Format.toString("cannot use the environment: %", Errors.message(error))
            }

            renderer.profiler().endJob(baking)
        }

        // A completed shader cook can replace a mask fallback meanwhile. Redraw its depth before
        // trusting tiles produced by the previous pipeline.
        if view.fallbacks and fallbacksChanged(vulkan, swappedPipelines)
        {
            renderer.shadows.retainedViews = 0
        }

        return result
    }
}

// The world of one frame slot of a [[Prism.View]], and the hand-off that relays the producer's
// world into it.
#[Swag.NoCopy]
private struct ViewWorldSlot
{
    world: RenderWorld
    relay: WorldHandoff     // Carries the changes of the producer's world since the slot's last frame.
}

// The worlds the thread of a [[Prism.View]] draws, and what fills them.
//
// A producer changes one world: the view poses `extracted` with its players, or a program's
// thread changes its own and hands it over into `mirror`. Each frame draws the world of its slot,
// which its own hand-off brings to the producer's world by the slots changed since the slot's
// last frame, so that a frame may still read its world while the next frame's slot takes the
// producer's changes. The slot worlds continue the producer's change log, so the renderer follows
// the changes from one slot to the next instead of comparing every instance.
#[Swag.NoCopy]
private struct ViewWorlds
{
    extracted: RenderWorld             // Extracted from the view's scene and posed by `players`.
    mirror:    RenderWorld             // What the attached hand-off carried.
    source:    maybe *WorldHandoff     // Hand-off `mirror` follows; only compared, never read.
    slots:     [2] ViewWorldSlot       // What the frames draw, by frame slot.
    slot:      u32                     // Slot of the last frame.
    rig:       AnimationRig
    pose:      AnimationInstance
    players:   Array!{AnimationPlayer}
    posed:     bool     // Whether `extracted` holds the pose of `players`.
    mirrored:  bool     // Whether the last frame drew `mirror`.
    received:  u64      // Hand-offs applied to `mirror`.
}

private impl ViewWorlds
{
    // Returns the world the producer changes: the mirror of the attached hand-off, or the
    // extracted world.
    mtd world(mirrored: bool)->*RenderWorld => mirrored ? ref .mirror : ref .extracted

    // Returns the slot of the next frame.
    mtd nextSlot()->u32
    {
        .slot = (.slot + 1) % cast(u32, .slots.count)
        return .slot
    }

    // Brings the world of frame slot `slot` up to date, as the first job of the frame's graph:
    // applies to `mirror` what the hand-off attached to `view` carried since the frame before, or
    // poses `extracted` with the players when they changed, then relays that world into the
    // slot's. A changed world, or a frame that draws the other one, drops the shadows the
    // renderer retained.
    mtd prepare(view: *View, renderer: *Renderer, mirrored: bool, slot: u32)
    {
        let profiler = renderer.profiler()
        var changed  = mirrored != .mirrored
        .mirrored = mirrored
        if mirrored
        {
            let receiving = profiler.beginJob("receive")
            defer profiler.endJob(receiving)
            Sync.scopedLock(ref view.handoffMutex)
            if let handoff = view.handoff
            {
                // Another hand-off starts from its next whole copy, not from what this one carried.
                if handoff != .source
                {
                    .mirror.clear()
                    .source = handoff
                    changed = true
                }

                let count = handoff.receive(ref .mirror)
                .received += count
                changed   = changed or count != 0
            }
        }
        else if not .posed
        {
            // Without players the scene takes its rest pose.
            let animating = profiler.beginJob("animation")
            .pose.players.clear()
            .pose.players.add(.players.toSlice())
            .pose.evaluate(ref .extracted)
            profiler.endJob(animating)
            .posed  = true
            changed = true
        }

        // The slot takes what the producer changed since the slot's last frame.
        let relaying = profiler.beginJob("relay")
        let target   = ref .slots[slot]
        discard target.relay.publish(.world(mirrored))
        discard target.relay.receive(ref target.world)
        profiler.endJob(relaying)

        if changed
        {
            renderer.dropRetainedShadows = true
        }
    }
}

// Returns whether the streaming loaders of `renderer` have nothing left to read or decode.
internal func streamingIdle(renderer: *Renderer)->bool
{
    if let images = renderer.imageStreaming where not images.loader.isIdle()
    {
        return false
    }

    if let meshes = renderer.meshStreaming where not meshes.loader.isIdle()
    {
        return false
    }

    return true
}
