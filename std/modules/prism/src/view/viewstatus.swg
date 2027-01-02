#global public

using Core, Core.Math

// CPU timestamps for the result identified by [[Prism.ViewStatus.completedFrame]].
//
// Both are ticks from [[Core.Time.monotonicTicks]]. A zero pair means no frame result was
// published for that serial, as when a startup failure or device loss retires an unstarted request.
// In a borrowed view the publication hands off a graphics ticket. The presenter observes
// readiness through [[Prism.View.takeBorrowedFrame]].
struct ViewCompletionTiming
{
    public
    {
        requestedAt: u64     // When the view accepted the request from its owner.
        publishedAt: u64     // When the worker published the result to the owner.
    }
}

// The Vulkan profile captured when an owned or borrowed view opens.
struct ViewDeviceProfile
{
    public readonly
    {
        opened:            bool                   // Whether the view completed startup and captured its device profile.
        adapterId:         Guid128                // UUID of the selected physical adapter.
        features:          Gpu.DeviceFeatures     // Capabilities enabled on the logical device.
        queueFamilies:     [3] u32                // Family indices in [[Gpu.QueueKind]] order. Equal indices share a native queue.
        enabledExtensions: Array!{String}         // Owned names of the extensions enabled at logical device creation.
        extensionFeatures: Gpu.VulkanExtensionFeatures     // Extension feature bits enabled on this device.
    }
}

internal impl ViewDeviceProfile
{
    func capture(device: *const Gpu.VulkanDevice)->ViewDeviceProfile
    {
        var result = ViewDeviceProfile{opened: true, adapterId: device.adapterId(), features: device.features(),
                                       queueFamilies: [device.queueFamily(.Graphics), device.queueFamily(.Compute),
                                                       device.queueFamily(.Transfer)],
                                       extensionFeatures: device.enabledExtensionFeatures()}
        for name in device.enabledDeviceExtensions()
        {
            result.enabledExtensions.add(String.from(name))
        }

        return result
    }
}

// Preserves the details of a [[Gpu.VulkanStartupError]] reported by the view worker.
struct ViewStartupFailure
{
    public readonly
    {
        known:            bool       // Whether Vulkan reported a structured startup failure.
        reason:           Gpu.VulkanStartupFailure     // Vulkan's diagnosis when `known` is true.
        availableVersion: u32        // Packed version from a loader or adapter version failure, or zero.
        requirement:      String     // Owned name of the missing capability when supplied.
    }
}

internal impl ViewStartupFailure
{
    func capture(error: any)->ViewStartupFailure
    {
        if error is Gpu.VulkanStartupError as startup
        {
            return {known: true, reason: startup.reason, availableVersion: startup.availableVersion,
                    requirement: String.from(startup.requirement)}
        }

        return {}
    }
}

// Reports the render worker's progress and its latest error.
//
// `deviceLost` identifies a terminal graphics-device failure. Subsequent requests complete
// with this error. The first loss keeps its frame and observation time while later requests
// retire. Create a new view on a working device to resume drawing.
// `presentedAt` uses [[Core.Time.monotonicTicks]] from the host notification. A presenter can
// notify the view while painting, before the hardware displays that frame.
struct ViewStatus
{
    public
    {
        requestedFrame:   u64                // Most recent request serial, or zero before the first request.
        pendingFrame:     u64                // Request serial waiting to enter the renderer, or zero when none is queued.
        completedFrame:   u64                // Last finished request, including requests retired with a terminal failure.
        startupFailed:    bool               // Whether the renderer failed to open.
        startupFailure:   ViewStartupFailure // Vulkan startup details when the backend supplied them.
        failure:          String             // Startup, frame or device failure, or an empty string.
        drawnMeshRegions: u32                // Cluster draws of dense primitives in the completed frame, zero before a frame or on failure.
        worldHandoffs:    u64                // Hand-offs from attached [[Prism.WorldHandoff]] values applied up to the completed frame.
        resolution:       ViewResolution     // Sizes of the completed frame, zero before a frame.
        completedTiming:  ViewCompletionTiming    // Host timestamps for the same completed request.
        completedOriginRevision: u64         // Coordinate origin of that request's world, or zero when unspecified.
        completedSimulationTick: SimulationTick // Tick published with that request's world, when supplied.
        deviceLost:       bool               // Whether this view has observed terminal device loss.
        deviceLossFrame:  u64                // Request serial that reported the loss, or zero when no frame reported it.
        deviceLossObservedAt: u64            // Host monotonic ticks when the view recorded the first loss, or zero before loss.
        replacedRequests: u64                // Requests replaced by newer requests before rendering started.
        lastReplacedFrame: u64               // Serial of the latest replaced request, or zero before a replacement.
        skippedReadbacks:  u64               // Frame readbacks skipped when a newer copy completed in the same poll.
        lastSkippedReadbackFrame: u64        // Latest frame serial counted in `skippedReadbacks`, or zero before a skip.
        replacedUnreadFrames: u64            // Published CPU images replaced before [[Prism.View.takeFrame]].
        lastReplacedUnreadFrame: u64         // Latest serial counted in `replacedUnreadFrames`, or zero before a replacement.
        borrowedFrameOffers: u32             // Published borrowed frames awaiting a take, including unfinished GPU submissions.
        heldBorrowedFrames: u32              // Borrowed frames taken by the presenter and still held.
        skippedBorrowedFrames: u64           // Borrowed frame offers superseded by a frame taken by the presenter.
        lastSkippedBorrowedFrame: u64        // Highest serial counted in `skippedBorrowedFrames`, or zero before a skip.
        presentedFrame:   u64                // Current serial reported by [[Prism.View.setPresentedFrame]], or zero when released.
        presentedAt:      u64                // Host time of the first notification for the current serial, or zero when released.
    }
}

// The sizes of a frame of a [[Prism.View]]: what its scene passes render at, and the size of its
// target after the upscaler ([[Prism.ResolutionSettings]]).
struct ViewResolution
{
    public
    {
        renderWidth:  u32     // Width in pixels of the scene passes.
        renderHeight: u32     // Height in pixels of the scene passes.
        outputWidth:  u32     // Width in pixels of the target.
        outputHeight: u32     // Height in pixels of the target.
    }
}

impl ViewResolution
{
    // Returns whether the scene renders below the size of the target, so that an upscaler fills the difference.
    mtd const isUpscaled()->bool => .renderWidth != .outputWidth or .renderHeight != .outputHeight
}

// Counts resource preparation for the scene the worker is processing.
struct ViewCookStats
{
    public
    {
        shaders:              ViewCookCount     // Shader compilations absent from the cook cache.
        environment:          ViewCookCount     // Environment bakes.
        meshes:               ViewCookCount     // Mesh level cooks.
        textures:             ViewCookCount     // Image level cooks.
        pipelines:            ViewCookCount     // Observed native pipeline preparations, counted separately from shader-source compilation.
        pipelineName:         String            // Name of the most recently started pipeline still being prepared, empty when none is active.
        accelerationRestored: bool              // Whether the initial static ray structures came from the local cook cache.
        bc1:                  u32               // Successful image cooks that selected BC1, excluding cache hits.
        bc5:                  u32               // Successful image cooks that selected BC5, excluding cache hits.
        cache:                Cook.CacheStats   // Cook-cache counters from the last published frame.
        loading:              bool              // Whether the last frame left geometry or images to read, decode or place.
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

private struct ViewPipelineWork
{
    ticket: u64
    name:   String
}

internal struct ViewActivityLog
{
    cache: Cook.CacheStats
    mutex:                Swag.Mutex
    pending:              ViewActivity
    hud:                  maybe *DebugDraw.Hud     // Where the cooking is logged, while `logs` is set.
    logs:                 bool = true     // Follows [[Prism.ViewHud]]: the HUD shows, with its log.
    bc1:                  u32
    bc5:                  u32
    accelerationRestored: bool
    streaming:            bool             // Whether the last frame left geometry or images to read, decode or place.
    cookGeneration:       u64              // Changes when the view replaces its source scene.
    cooks:                [ViewCookKinds] ViewCookCount     // Per [[Prism.ViewCook]], since the scene was set.
    group:                ViewPrepareGroup     // The log group of the work, while it lasts.
    failures:             Array!{String}     // Why cooks failed, since the scene was set. The first ones only.
    pipelineWork:         Array!{ViewPipelineWork}
    pipelineTicket:       u64
}

internal impl ViewActivityLog
{
    // Both operations read the work under the caller's activity lock.
    mtd const activePipeline()->string => .pipelineWork.isEmpty() ? "" : .pipelineWork.backPtr().name.toString()

    mtd showCooks(failedPipeline: string = "")
        where ends any DebugDraw.Hud.groups
    {
        if .logs and .hud
        {
            logViewCooks(.hud, ref .group, .cooks, failedPipeline)
        }
    }
}

internal func reportViewActivity(log: maybe *ViewActivityLog, activity: ViewActivity, generation = Swag.U64.Max)
{
    if log
    {
        Sync.scopedLock(ref log.mutex)
        if generation == Swag.U64.Max or generation == log.cookGeneration
        {
            log.pending |= activity
        }
    }
}

internal func reportViewAccelerationRestore(log: maybe *ViewActivityLog)
{
    if log
    {
        Sync.scopedLock(ref log.mutex)
        log.accelerationRestored = true
    }
}

// Counts one cook event of `kind` and logs the counts of its kind on the HUD.
internal func reportViewCook(log: maybe *ViewActivityLog, kind: ViewCook, event: ViewCookEvent, format = TextureFormat.Rgba8, generation = Swag.U64.Max)
    where ends any DebugDraw.Hud.groups
{
    if not log
    {
        return
    }

    Sync.scopedLock(ref log.mutex)
    if generation != Swag.U64.Max and generation != log.cookGeneration
    {
        return
    }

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

    case .Unavailable:
        count.failed += 1

    case .Cancelled:
        count.cooking -= Math.min(count.cooking, 1)

    case .Dropped:
        count.queued -= Math.min(count.queued, 1)
    }

    log.showCooks()
}

// Counts the shared job, including jobs abandoned before their decode can start.
internal func trackViewCook(desc: *Streaming.RequestDesc, log: maybe *ViewActivityLog, kind: ViewCook, retry: bool, generation: u64)
    where desc.queued keeps log
    where desc.skipped keeps log
{
    if not log
    {
        return
    }

    let activity: *ViewActivityLog = log
    desc.queued = func|activity, kind, generation|()
    {
        reportViewCook(activity, kind, .Queued, generation: generation)
    }

    desc.skipped = func|activity, kind, retry, generation|(failure: Streaming.RequestFailureKind)
    {
        Sync.scopedLock(ref activity.mutex)
        if generation != activity.cookGeneration
        {
            return
        }

        let count = ref activity.cooks[cast(u32, kind)]
        count.queued -= Math.min(count.queued, 1)
        let canRetry = failure == .Read or failure == .DependencyRead
        if failure != .None and (retry or not canRetry)
        {
            count.failed += 1
        }

        activity.showCooks()
    }
}

// A retry leaves no warning. The HUD tells that meshes are degraded, and the failures tell why.
internal func reportViewMeshLoadFailure(log: maybe *ViewActivityLog, name, message: string, generation: u64)
{
    if message.count
    {
        noteViewCookFailure(log, name, message, generation)
        reportViewCookProblem(log, .Meshes, name, "some are degraded", generation: generation)
    }
}

// Records why the cook of `name` failed, for [[Prism.View.cookFailures]].
internal func noteViewCookFailure(log: maybe *ViewActivityLog, name, message: string, generation: u64)
{
    const MaximumFailures = 256_u64
    if not log
    {
        return
    }

    Sync.scopedLock(ref log.mutex)
    if generation == log.cookGeneration and log.failures.count < MaximumFailures
    {
        log.failures.add(Format.toString("%: %", name, message))
    }
}

internal func reportViewCookProblem(log: maybe *ViewActivityLog, kind: ViewCook, name, message: string, lifetime = DebugDraw.Hud.Forever, generation = Swag.U64.Max)
{
    if not log
    {
        return
    }

    Sync.scopedLock(ref log.mutex)
    if generation != Swag.U64.Max and generation != log.cookGeneration
    {
        return
    }

    if let hud = log.hud where log.logs and message.count
    {
        if lifetime == DebugDraw.Hud.Forever
        {
            hud.setWarning(cookWarningKey(kind), Format.toString("%: %", cookName(kind), message), .Warning, .Error)
            return
        }

        let runs: [1] DebugDraw.HudRun = [{String.from(message)}]
        hud.set(.BottomRight, cookKey(kind), DebugDraw.HudMessage{category: name, runs: runs, icon: .Warning, dismissible: true}, lifetime)
    }
}

// Shows the shaders that the device compiled for the scene, and those it compiles now.
internal func reportViewShaders(log: *ViewActivityLog, compiled, compiling: u32)
    where ends any DebugDraw.Hud.groups
{
    Sync.scopedLock(ref log.mutex)
    let count = ref log.cooks[cast(u32, ViewCook.Shaders)]
    if count.cooked == compiled and count.cooking == compiling
    {
        return
    }

    count.cooked  = compiled
    count.cooking = compiling
    log.showCooks()
}

// Shows the pipelines of a view that borrows its device, which no observer reports to it.
internal func reportViewPipelines(log: *ViewActivityLog, sample: ViewCookCount)
    where ends any DebugDraw.Hud.groups
{
    Sync.scopedLock(ref log.mutex)
    let count = ref log.cooks[cast(u32, ViewCook.Pipelines)]
    if count.queued == sample.queued and count.cooking == sample.cooking and
       count.cooked == sample.cooked and count.failed == sample.failed
    {
        return
    }

    deref count = sample
    log.showCooks()
}

impl Gpu.IPipelineObserver for ViewActivityLog
{
    mtd impl begin(name: string, queued: bool)->u64 => beginViewPipeline(me, name, queued)

    mtd impl finish(ticket: u64, succeeded: bool)
    {
        endViewPipeline(me, ticket, succeeded)
    }

    mtd impl queue(event: Gpu.PipelineQueueEvent)
    {
        reportViewCook(me, .Pipelines, event == .Queued ? .Queued : .Dropped)
    }
}

// Routes device progress to the view's pipeline counters and work list.
internal func viewPipelineObserver(log: maybe *ViewActivityLog)->maybe Gpu.IPipelineObserver
    where result keeps log
{
    if let observed = log
    {
        let observer: Gpu.IPipelineObserver = observed
        return observer
    }

    return null
}

// Records the native pipeline work separately from the shader-source cache counter.
internal func beginViewPipeline(log: maybe *ViewActivityLog, name: string, queued = false)->u64
{
    if not log
    {
        return 0
    }

    Sync.scopedLock(ref log.mutex)
    log.pending        |= .Shaders
    log.pipelineTicket += 1
    log.pipelineWork.add({log.pipelineTicket, String.from(name)})
    let pipelines = ref log.cooks[cast(u32, ViewCook.Pipelines)]
    if queued
    {
        pipelines.queued -= Math.min(pipelines.queued, 1)
    }

    pipelines.cooking += 1
    log.showCooks()

    return log.pipelineTicket
}

internal func endViewPipeline(log: maybe *ViewActivityLog, ticket: u64, succeeded: bool)
    where ends any DebugDraw.Hud.groups
    where ends log.pipelineWork
{
    if not log
    {
        return
    }

    Sync.scopedLock(ref log.mutex)
    for work, index in log.pipelineWork where work.ticket == ticket
    {
        var failedName: String
        if not succeeded
        {
            failedName = work.name
        }

        log.pipelineWork.removeAtOrdered(index)
        let count = ref log.cooks[cast(u32, ViewCook.Pipelines)]
        count.cooking -= 1
        if succeeded
        {
            count.cooked += 1
        }
        else
        {
            count.failed += 1
        }

        log.showCooks(failedName)
        return
    }
}

// Shows the assets in view that have nothing to draw yet, and the cooks that wait for host memory:
// `waitingMeshes` of any mesh, and the images in view that `memory` counts. Internal loader requests
// say nothing of what the picture still misses, so they have no row.
internal func reportViewLoads(log: *ViewActivityLog, memory: RendererMemory, waitingMeshes: u32)
    where ends any DebugDraw.Hud.groups
{
    Sync.scopedLock(ref log.mutex)
    let geometry = updateMissing(ref log.cooks[cast(u32, ViewCook.Geometry)], memory.meshVisible, memory.meshMissing, memory.meshFailed)
    let images   = updateMissing(ref log.cooks[cast(u32, ViewCook.Images)], memory.imageVisible, memory.imageMissing, memory.imageFailed)
    let meshes   = updateWaiting(ref log.cooks[cast(u32, ViewCook.Meshes)], waitingMeshes)
    let textures = updateWaiting(ref log.cooks[cast(u32, ViewCook.Textures)], memory.imageWaitingCook)
    if geometry or images or meshes or textures
    {
        log.showCooks()
    }
}

// The failed assets have a warning of their own.
private func updateMissing(count: *ViewCookCount, visible, missing, failed: u32)->bool
{
    let left    = missing - Math.min(missing, failed)
    let done    = visible - Math.min(visible, missing)
    let changed = count.queued != left or (left and count.cooked != done)
    count.queued = left
    count.cooked = done
    return changed
}

private func updateWaiting(count: *ViewCookCount, waiting: u32)->bool
{
    let changed = count.waiting != waiting
    count.waiting = waiting
    return changed
}

// Forgets cooks whose requests were released before decoding once the loaders are idle.
internal func settleViewCooks(log: *ViewActivityLog, loadersIdle: bool)
    where ends any DebugDraw.Hud.groups
{
    if not loadersIdle
    {
        return
    }

    Sync.scopedLock(ref log.mutex)
    var changed = false
    for ref count, index in log.cooks where count.queued and (index == cast(u32, ViewCook.Meshes) or index == cast(u32, ViewCook.Textures))
    {
        count.queued = 0
        changed      = true
    }

    if changed
    {
        log.showCooks()
    }
}

// Forgets the counts of the previous scene. Native work on this device can still be active.
internal func resetViewCooks(log: *ViewActivityLog)->u64
    where ends any DebugDraw.Hud.groups
{
    Sync.scopedLock(ref log.mutex)
    log.cookGeneration += 1
    log.pending &= ~(ViewActivity.Meshes | ViewActivity.Textures)
    log.bc1 = 0
    log.bc5 = 0
    log.accelerationRestored = false
    log.failures.clear()
    let queued  = log.cooks[cast(u32, ViewCook.Pipelines)].queued
    let shaders = log.cooks[cast(u32, ViewCook.Shaders)].cooking
    // The device keeps its pipelines, those that failed too, when a complete scene replaces its first part.
    let failed  = log.cooks[cast(u32, ViewCook.Pipelines)].failed
    for index in log.cooks.count
    {
        log.cooks[index] = {}
    }

    log.cooks[cast(u32, ViewCook.Pipelines)].queued = queued
    log.cooks[cast(u32, ViewCook.Pipelines)].failed = failed
    log.cooks[cast(u32, ViewCook.Shaders)].cooking  = shaders

    log.group.reset(log.hud)
    if let hud = log.hud
    {
        hud.remove(.BottomRight, cookKey(.Meshes))
        hud.remove(.BottomRight, cookKey(.Textures))
    }

    log.cooks[cast(u32, ViewCook.Pipelines)].cooking = cast(u32, log.pipelineWork.count)
    log.showCooks()
    return log.cookGeneration
}
