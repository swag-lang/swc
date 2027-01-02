#global public

using Core, Core.Math

// What a [[Prism.View]] tells over its frames, with [[Prism.View.setHud]].
//
// A [[Prism.DebugDraw.Hud]] owned by the view shows how the picture differs from its defaults,
// the work that prepares the scene, measured frame times, a statistics panel at the top right with
// the memory of the device against its budget, and
// warnings when an important budget is exceeded.
struct ViewHud
{
    public
    {
        visible:    bool = true     // Whether the view draws any text over its frames.
        modes:      bool = true     // The top-left badges of the ways the picture differs from its defaults.
        log:        bool = true     // Messages and the preparation of the scene in the bottom-right panel.
        frameRate:  bool = true     // The frame rate and the CPU and GPU times at the bottom left; measures the frames.
        memory:     bool = true     // The device memory the process uses against its budget, and the streamed geometry and images against theirs, in the statistics panel at the top right.
        resolution: bool = true     // Warn when frame time brings the render size below the quality target.
        warnings:   bool = true     // A large red band in the statistics panel while an important budget is exceeded, such as the device memory ([[Prism.View.warnings]]); it replaces the reading of that budget.
        #[Gui.Properties.Hidden]
        scale: f32 = 1     // Pixels of the frame per logical pixel of the text, for dense displays.
        style: DebugDraw.HudStyle     // Sizes in logical pixels, and colors.
    }
}

impl View
{
    // Sets what the view tells over the frames requested from now on.
    mtd setHud(hud: ViewHud)
        where ends any DebugDraw.Hud.groups
    {
        Sync.scopedLock(ref .mutex)
        .hudSettings = hud
        for ref renderedView in .renderViews
        {
            renderedView.hudVisible = hud.visible
        }
        scope
        {
            Sync.scopedLock(ref .activity.mutex)
            let logs = hud.visible and hud.log
            if logs != .activity.logs
            {
                .activity.logs = logs
                if logs
                {
                    .activity.showCooks()
                }
                else
                {
                    .activity.group.reset(.activity.hud)
                }
            }
        }

        .hud.setStyle(hud.style.scaled(hud.scale))
    }

    // Lists at the top left how the frames differ from the owner's defaults, in place of the
    // modes the view finds in its render settings, from the next frame on.
    //
    // The owner acts on a close mark that [[Prism.View.hudTarget]] reports. See
    // [[Prism.DebugDraw.Hud.setBadges]] for `title` and `resetLabel`.
    mtd setBadges(title, resetLabel: string, badges: [..] const DebugDraw.HudBadge)
        where ends .badges.items
    {
        Sync.scopedLock(ref .mutex)
        with .badges
        {
            .owned = true
            .title = title
            .reset = resetLabel
            .items.clear()
            .items.add(badges)
        }

        .badgesRevision += 1
    }

    // Shows `name`, such as the quality preset of the frames, after the times at the bottom left. Nothing
    // follows them when it is empty.
    mtd setQualityName(name: string)
    {
        Sync.scopedLock(ref .mutex)
        if .qualityName != name
        {
            .qualityName = name
        }
    }

    // Returns the close mark or link of the HUD under `x`, `y`, in pixels of the last frame.
    mtd hudTarget(x, y: f32)->DebugDraw.HudTarget => .hud.hit(x, y)

    // Places the pointer at `x`, `y`, in pixels of the frame: following frames highlight the
    // close mark or link under it.
    mtd setHudPointer(x, y: f32)->void => .hud.setPointer(x, y)

    // Takes the pointer away from the frames.
    mtd clearHudPointer()->void => .hud.clearPointer()

    // Closes the log message `id`, as [[Prism.View.hudTarget]] reports it, from the next frame on.
    mtd dismissHudMessage(id: u64)->void => .hud.dismiss(id)

    // Returns why cooks failed since the scene was set, as `name: reason`. The first ones only.
    mtd cookFailures()->Array!{String}
    {
        Sync.scopedLock(ref .activity.mutex)
        return .activity.failures
    }

    // Closes the warning `key`, as [[Prism.View.hudTarget]] reports it, from the next frame on.
    mtd closeHudWarning(key: string)->void => .hud.closeWarning(key)

    // Shows the owner's `text` as the warning `key` at the top right, until
    // [[Prism.View.removeHudWarning]]; a warning that the user closed stays closed.
    mtd setHudWarning(key, text: string, severity = DebugDraw.HudSeverity.Warning, icon = DebugDraw.HudIcon.None)->void => .hud.setWarning(key, text, severity, icon)

    // Removes the owner's warning `key`, if any.
    mtd removeHudWarning(key: string)->void => .hud.removeWarning(key)

    // Shows the owner's `message` in the bottom-right log for `lifetime` milliseconds, unless the
    // log is turned off.
    mtd postHudMessage(message: DebugDraw.HudMessage, lifetime = DebugDraw.Hud.Lifetime)
    {
        scope
        {
            Sync.scopedLock(ref .mutex)
            if not .hudSettings.visible or not .hudSettings.log
            {
                return
            }
        }

        .hud.post(.BottomRight, message, lifetime)
    }
}

// Badges of a view, as its owner sets them or as the view derives them.
internal struct ViewBadges
{
    owned: bool     // Whether the owner set them; the view derives none then.
    title: String
    reset: String
    items: Array!{DebugDraw.HudBadge}
}

internal impl ViewBadges
{
    mtd const opEquals(other: ViewBadges)->bool
    {
        if .owned != other.owned or
           .title != other.title or
           .reset != other.reset or
           .items.count != other.items.count
        {
            return false
        }

        for item, index in .items
        {
            let peer = ref other.items[index]
            if item.key != peer.key or
               item.label != peer.label or
               item.value != peer.value or
               item.tone != peer.tone or
               item.dismissible != peer.dismissible
            {
                return false
            }
        }

        return true
    }
}

// What the view's thread knows of the text it tells, between two frames.
internal struct ViewHudState
{
    settings:      ViewHud
    quality:       String     // Follows [[View.setQualityName]].
    nextRateAt:    u64     // Monotonic milliseconds before the frame rate is read again.
    rateShown:     bool
    rateFrame:     u64
    rateSubmitNs:  u64
    owner:         ViewBadges     // The badges of the owner, taken with their revision.
    ownerRevision: u64
    shown:         ViewBadges         // What the top-left panel shows.
    clocks:        ClockWatch
    budgets:       ViewWarnings       // The budgets the frames exceed, shown or not.
    warningsShown: Array!{String}     // Keys of the warnings the HUD shows.
    shownRevision: u64                // Revision of `budgets` the HUD shows.
    failuresTold:  bool               // Whether the warnings of the cooks told of the failed assets at that time.
}

internal impl ViewHudState
{
    // Milliseconds between two readings of the frame rate, so that it can be read.
    const RatePeriodMs = 250_u64

    // Shows the owner's badges, or those of the render settings that differ from their defaults.
    mtd updateModes(hud: *DebugDraw.Hud, settings: RenderSettings)
        where ends hud.badges.items
    {
        var badges: ViewBadges
        if .settings.visible and .settings.modes
        {
            if .owner.owned
            {
                badges = .owner
            }
            else
            {
                badges.title = "Modified rendering"
                let view = debugViewName(settings.screenSpace.debugView)
                if view.count
                {
                    badges.items.add({key: String.from("debug-view"), label: String.from(view), dismissible: false})
                }

                if settings.mode != .Lit and settings.mode != .AmbientOcclusion
                {
                    badges.items.add({key: String.from("mode"), label: String.from(settings.mode.displayName()), dismissible: false})
                }
            }
        }

        if badges.items.isEmpty()
        {
            badges.title.clear()
            badges.reset.clear()
        }

        if badges != .shown
        {
            hud.setBadges(badges.title, badges.reset, badges.items.toSlice())
            .shown = #move badges
        }
    }

    // Reads the memory into the statistics panel at the top right, then the
    // frame rate at the bottom left.
    //
    // A budget whose warning the HUD shows has no reading of its own: the band replaces it.
    mtd updateReadings(hud: *DebugDraw.Hud, stats: *const FrameStats, memory: RendererMemory, rendered: bool)
    {
        let now        = Time.monotonicMilliseconds()
        let visible    = .settings.visible
        let warned     = visible and .settings.warnings
        let showDevice = visible and .settings.memory and not (warned and .budgets.has(ViewWarnings.DeviceMemoryKey))
        let showMeshes = visible and .settings.memory and not (warned and .budgets.has(ViewWarnings.GeometryKey))
        let showImages = visible and .settings.memory and not (warned and .budgets.has(ViewWarnings.ImageKey))
        let showRate   = visible and .settings.frameRate
        if not showDevice
        {
            hud.remove(.TopRight, MemoryKey)
        }

        if not showMeshes
        {
            hud.remove(.TopRight, GeometryKey)
        }

        if not showImages
        {
            hud.remove(.TopRight, ImagesKey)
        }

        if not showRate and .rateShown
        {
            hud.remove(.BottomLeft, FrameRateKey)
            .rateShown = false
            .rateSubmitNs = 0
        }

        if not rendered or
           now < .nextRateAt or
           not (showDevice or showMeshes or showImages or showRate)
        {
            return
        }

        let forever = DebugDraw.Hud.Forever
        let lines   = memoryRuns(memory)
        if showDevice
        {
            hud.set(.TopRight, MemoryKey, DebugDraw.HudMessage{category: "VRAM", runs: lines.device, icon: .VideoMemory}, forever)
        }

        if showMeshes
        {
            hud.set(.TopRight, GeometryKey, DebugDraw.HudMessage{category: "Geometry", runs: lines.geometry, icon: .Meshes}, forever)
        }

        if showImages
        {
            hud.set(.TopRight, ImagesKey, DebugDraw.HudMessage{category: "Textures", runs: lines.images, icon: .Textures}, forever)
        }

        if showRate
        {
            let runs = frameRateRuns(stats, .submissionPeriod(stats), .quality)
            hud.set(.BottomLeft, FrameRateKey, DebugDraw.HudMessage{runs: runs, icon: .None}, DebugDraw.Hud.Forever)
            .rateShown = true
        }

        .nextRateAt = now + RatePeriodMs
    }

    // Measure the frames between HUD readings, including stalls between
    // submissions. The profiler's median can still describe a previous scene.
    mtd submissionPeriod(stats: *const FrameStats)->f64
    {
        var period = stats.frameMs
        if .rateSubmitNs and stats.submitNs > .rateSubmitNs and stats.frameIndex > .rateFrame
        {
            period = cast(f64, stats.submitNs - .rateSubmitNs) / cast(f64, stats.frameIndex - .rateFrame) / 1_000_000
        }

        .rateFrame = stats.frameIndex
        .rateSubmitNs = stats.submitNs
        return period
    }

    // Raises the warnings of the budgets `memory` exceeds at `now`, and shows those held at the
    // top of the statistics panel while the HUD shows warnings.
    // `shaders` is what the last save of a watched shader file needs from its author, or empty.
    mtd updateWarnings(hud: *DebugDraw.Hud, memory: RendererMemory, now: u64, cook: Cook.CacheStats = {}, shaders: string = "")
    {
        .budgets.checkShaders(shaders, now)
        .budgets.check(memory, now, cook)
        let show     = .settings.visible and .settings.warnings
        let revision = show ? .budgets.revision : 0
        let told     = tellsFailures(hud, memory)
        if revision == .shownRevision and told == .failuresTold and (show or .warningsShown.isEmpty())
        {
            return
        }

        // The warnings that stay keep their place, and the scrolling of their text.
        for key in .warningsShown where not show or not .budgets.has(deref key) or (told and key == ViewWarnings.FailedKey)
        {
            hud.removeWarning(deref key)
        }

        .warningsShown.clear()
        if show
        {
            for item in .budgets.items where not told or item.warning.key != ViewWarnings.FailedKey
            {
                hud.setWarning(item.warning.key, item.warning.message, item.warning.severity, item.warning.icon)
                .warningsShown.add(item.warning.key)
            }
        }

        .shownRevision = revision
        .failuresTold  = told
    }
}

// Returns whether the warnings of the cooks already tell of every asset in view that failed.
private func tellsFailures(hud: *DebugDraw.Hud, memory: RendererMemory)->bool
{
    return (not memory.meshFailed or hud.hasWarning(cookWarningKey(.Meshes))) and
           (not memory.imageFailed or hud.hasWarning(cookWarningKey(.Textures)))
}

// Key of the line that reads the frame rate.
private const FrameRateKey = "frame-rate"

// Key of the line that reads the device memory.
private const MemoryKey = "memory"

// Keys of the lines that read the streamed geometry and images against their budgets.
private const GeometryKey = "geometry"
private const ImagesKey   = "images"


// Returns the device memory the process uses against its budget, then the streamed geometry and
// images against their budgets, the value of a line each.
internal func memoryRuns(memory: RendererMemory)->struct {device, geometry, images: [1] DebugDraw.HudRun}
{
    let device = memory.device
    let vram   = Format.toString("% / %", Format.byteSize(device.localUsage()), Format.byteSize(device.localBudget()))
    let meshes = Format.toString("% / %", Format.byteSize(memory.meshResident), Format.byteSize(memory.meshBudget))
    let images = Format.toString("% / %", Format.byteSize(memory.imageResident), Format.byteSize(memory.imageBudget))
    return {[{vram}], [{meshes}], [{images}]}
}

// Returns the frame cadence, the independently measured CPU and GPU durations, then `quality`, on one line.
internal func frameRateRuns(stats: *const FrameStats, period: f64, quality: string)->[3] DebugDraw.HudRun
{
    let rate   = period > 0 ? Format.toString("%{f1} fps", 1000 / period) : String.from("-- fps")
    let cpu    = stats.cpuMs > 0 ? Format.toString("%{f1}", stats.jobsMs) : String.from("--")
    let gpu    = stats.gpuTimed ? Format.toString("%{f1}", stats.gpuMs) : String.from("--")
    return [{rate, .Bold}, {Format.toString("  CPU % ms  GPU % ms", cpu, gpu)},
            {quality != "" ? Format.toString("  %", quality) : String{}}]
}

// What the HUD counts the cooking of.
internal enum ViewCook
{
    Shaders
    Environment
    Meshes
    Textures
    Geometry
    Images
    Pipelines
}

internal const ViewCookKinds = cast(u32, ViewCook.Pipelines) + 1

internal impl ViewCookCount
{
    // Work that remains, whether or not something runs now: a row that left while its work waits
    // would look like a preparation that stopped.
    mtd const remaining()->u32 => .queued + .cooking + .waiting
}

// One step of the cooking of an asset.
internal enum ViewCookEvent
{
    Queued          // A cook was requested and waits to begin.
    Started         // A cook began and has not ended.
    Finished        // A cook that began ended.
    Failed          // A cook that began could not finish.
    Cancelled       // A cook stopped after its last owner released it.
    Dropped         // A queued cook was given up before it began.
    Unavailable     // Admission or publication failed outside the running cook.
}

// Counts resource preparation for one kind of asset in the current scene.
public struct ViewCookCount
{
    public
    {
        queued:  u32     // Cooks requested that have not begun.
        cooking: u32     // Cooks in progress.
        cooked:  u32     // Cooks completed successfully.
        failed:  u32     // Cooks that ended in an error.
        waiting: u32     // Cooks that wait for host memory before they can be requested, none of them in `queued`.
    }
}

// Key of the log group of the work that prepares the scene.
internal const PrepareGroup = "prepare"

// The log group of the work that prepares the scene, while it lasts.
internal struct ViewPrepareGroup
{
    open: bool
    last: [ViewCookKinds] ViewCookCount     // Counts when the log last updated.
}

internal impl ViewPrepareGroup
{
    // Clears the previous scene's work and warnings.
    mtd reset(hud: maybe *DebugDraw.Hud)
        where ends hud.groups
    {
        if hud
        {
            hud.removeGroup(PrepareGroup)
            for kind in ViewCook
            {
                hud.remove(.BottomRight, cookKey(kind))
                hud.removeWarning(cookWarningKey(kind))
            }

            hud.reopenWarnings()
        }

        .open = false
        for index in .last.count
        {
            .last[index] = {}
        }
    }
}

// Keeps each kind's final counts for the log's exit transition. Failures leave a dismissible warning.
//
// Each row counts the whole scene.
internal func logViewCooks(hud: *DebugDraw.Hud, group: *ViewPrepareGroup, cooks: [..] const ViewCookCount, failedPipeline: string)
    where ends hud.groups
{
    let rows     = cookRows(cooks)
    let lastRows = cookRows(group.last)
    var busy     = false
    for row in rows where row.remaining() != 0
    {
        busy = true
        break
    }

    if busy and not group.open
    {
        hud.openGroup(PrepareGroup, "")
    }

    for kind in ViewCook
    {
        let index   = cast(u32, kind)
        let count   = ref cooks[index]
        let last    = ref group.last[index]
        let row     = ref rows[index]
        let isBusy  = row.remaining() != 0
        let key     = cookKey(kind)
        if isBusy or lastRows[index].remaining() != 0
        {
            let progress = DebugDraw.HudProgress{done: row.cooked, active: row.cooking, failed: row.failed,
                                                 total: row.cooked + row.failed + row.remaining(), waiting: row.waiting}
            if not isBusy
            {
                hud.finishProgress(PrepareGroup, key, progress)
            }
            else
            {
                hud.setProgress(PrepareGroup, key, cookName(kind), progress)
            }
        }

        if count.failed > last.failed
        {
            let label = kind == .Pipelines and count.failed == 1 and failedPipeline.count ? failedPipeline : cookName(kind)
            hud.setWarning(cookWarningKey(kind), Format.toString("%: % failed", label, count.failed), .Warning, .Error)
        }

        deref last = deref count
    }

    if not busy and group.open
    {
        hud.finishGroup(PrepareGroup)
    }

    group.open = busy
}

// Joins the counts that tell of the same assets, for one row each in the log.
private func cookRows(cooks: [..] const ViewCookCount)->[ViewCookKinds] ViewCookCount
{
    var result: #returntype
    for kind in [ViewCook.Shaders, ViewCook.Environment, ViewCook.Meshes, ViewCook.Textures]
    {
        result[cast(u32, kind)] = cooks[cast(u32, kind)]
    }

    // The pipelines that find their shaders in the cache are ready too soon to tell.
    let shaders = ref result[cast(u32, ViewCook.Shaders)]
    if shaders.cooked or shaders.cooking
    {
        let pipelines = ref cooks[cast(u32, ViewCook.Pipelines)]
        shaders.queued  += pipelines.queued
        shaders.cooking += pipelines.cooking
        shaders.cooked  += pipelines.cooked
        shaders.failed  += pipelines.failed
    }

    // An asset in view that is missing may be the one that cooks: the row takes the larger count, not the sum.
    func joinVisible(row: *ViewCookCount, visible: *const ViewCookCount)
    {
        row.queued += visible.queued - Math.min(visible.queued, row.remaining())
        let total = row.cooked + row.failed + row.remaining()
        let seen  = visible.cooked + visible.queued
        row.cooked += seen - Math.min(seen, total)
    }

    joinVisible(ref result[cast(u32, ViewCook.Meshes)], ref cooks[cast(u32, ViewCook.Geometry)])
    joinVisible(ref result[cast(u32, ViewCook.Textures)], ref cooks[cast(u32, ViewCook.Images)])
    return result
}

// Key of the row of a preparation group that counts the cooking of `kind`.
internal func cookKey(kind: ViewCook)->string
{
    switch kind
    {
    case .Shaders:     return "shaders"
    case .Environment: return "environment"
    case .Meshes:      return "meshes"
    case .Geometry:    return "visible-meshes"
    case .Images:      return "visible-textures"
    case .Textures:    return "textures"
    case .Pipelines:   return "pipelines"
    }
}

// Key of the warning that tells which cooks of `kind` failed.
internal func cookWarningKey(kind: ViewCook)->string
{
    switch kind
    {
    case .Shaders:     return "cook-shaders"
    case .Environment: return "cook-environment"
    case .Meshes:      return "cook-meshes"
    case .Geometry:    return "cook-visible-meshes"
    case .Images:      return "cook-visible-textures"
    case .Textures:    return "cook-textures"
    case .Pipelines:   return "cook-pipelines"
    }
}

// Label of the row of a preparation group that counts the cooking of `kind`.
internal func cookName(kind: ViewCook)->string
{
    switch kind
    {
    case .Shaders:     return "Shaders"
    case .Environment: return "Lighting"
    case .Meshes:      return "Meshes"
    case .Geometry:    return "Meshes"
    case .Images:      return "Textures"
    case .Textures:    return "Textures"
    case .Pipelines:   return "Shaders"
    }
}

private func debugViewName(view: ScreenSpaceDebugView)->string
{
    switch view
    {
    case .AmbientOcclusion: return "Ambient occlusion"
    case .BentNormals:      return "Bent normals"
    case .Reflections:      return "Reflections"
    case .IndirectDiffuse:  return "Indirect diffuse"
    case .ReflectionHits:   return "Reflection hits"
    case .MotionVectors:    return "Motion vectors"
    case .Normals:          return "Normals"
    case .Roughness:        return "Roughness"
    case .Clusters:         return "Clusters"
    default:                return ""
    }
}
