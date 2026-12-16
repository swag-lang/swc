#global public

using Core, Core.Math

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
