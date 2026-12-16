#global public

using Core, Core.Math

// What a [[Prism.View]] tells over its frames, with [[Prism.View.setHud]].
//
// A [[Prism.DebugDraw.Hud]] owned by the view shows how the picture differs from its defaults,
// the work that prepares the scene, and measured frame times.
struct ViewHud
{
    public
    {
        visible:   bool = true     // Whether the view draws any text over its frames.
        modes:     bool = true     // The top-left badges of the ways the picture differs from its defaults.
        log:       bool = true     // Messages and the preparation of the scene in the bottom-right panel.
        frameRate: bool = true     // The frame rate and the CPU and GPU times at the bottom left; measures the frames.
        #[Gui.Properties.Hidden]
        scale: f32 = 1     // Pixels of the frame per logical pixel of the text, for dense displays.
        style: DebugDraw.HudStyle     // Sizes in logical pixels, and colors.
    }
}

impl View
{
    // Sets what the view tells over the frames requested from now on.
    mtd setHud(hud: ViewHud)
    {
        Sync.scopedLock(ref .mutex)
        .hudSettings = hud
        scope
        {
            Sync.scopedLock(ref .activity.mutex)
            .activity.logs = hud.visible and hud.log
        }

        .hud.setStyle(hud.style.scaled(hud.scale))
    }

    // Lists at the top left how the frames differ from the owner's defaults, in place of the
    // modes the view finds in its render settings, from the next frame on.
    //
    // The owner acts on a close mark that [[Prism.View.hudTarget]] reports. See
    // [[Prism.DebugDraw.Hud.setBadges]] for `title` and `resetLabel`.
    mtd setBadges(title, resetLabel: string, badges: [..] const DebugDraw.HudBadge)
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

    // Returns the close mark or link of the HUD under `x`, `y`, in pixels of the last frame.
    mtd hudTarget(x, y: f32)->DebugDraw.HudTarget => .hud.hit(x, y)

    // Places the pointer at `x`, `y`, in pixels of the frame: following frames highlight the
    // close mark or link under it.
    mtd setHudPointer(x, y: f32) => .hud.setPointer(x, y)

    // Takes the pointer away from the frames.
    mtd clearHudPointer() => .hud.clearPointer()

    // Closes the log message `id`, as [[Prism.View.hudTarget]] reports it, from the next frame on.
    mtd dismissHudMessage(id: u64) => .hud.dismiss(id)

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
    nextRateAt:    u64     // Monotonic milliseconds before the frame rate is read again.
    rateShown:     bool
    owner:         ViewBadges     // The badges of the owner, taken with their revision.
    ownerRevision: u64
    shown:         ViewBadges     // What the top-left panel shows.
}

internal impl ViewHudState
{
    // Milliseconds between two readings of the frame rate, so that it can be read.
    const RatePeriodMs = 250_u64

    // Shows the owner's badges, or those of the render settings that differ from their defaults.
    mtd updateModes(hud: *DebugDraw.Hud, settings: RenderSettings)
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

                if settings.neutralLighting
                {
                    badges.items.add({key: String.from("lighting"), label: String.from("Neutral lighting"), dismissible: false})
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

    // Reads the frame rate.
    mtd updateReadings(hud: *DebugDraw.Hud, stats: *const FrameStats, rendered: bool)
    {
        let now = Time.monotonicMilliseconds()
        if not .settings.visible or not .settings.frameRate
        {
            if .rateShown
            {
                hud.remove(.BottomLeft, FrameRateKey)
                .rateShown = false
            }

            return
        }

        if rendered and now >= .nextRateAt
        {
            let runs = frameRateRuns(stats)
            hud.set(.BottomLeft, FrameRateKey, DebugDraw.HudMessage{runs: runs, icon: .None}, DebugDraw.Hud.Forever)
            .rateShown  = true
            .nextRateAt = now + RatePeriodMs
        }
    }
}

// Key of the line that reads the frame rate.
private const FrameRateKey = "frame-rate"

// Returns the frame cadence and the independently measured CPU and GPU durations, on one line.
internal func frameRateRuns(stats: *const FrameStats)->[2] DebugDraw.HudRun
{
    let period = stats.recentFrame.samples ? stats.recentFrame.median : stats.frameMs
    let fps    = period > 0 ? Format.toString("%{f1}", 1000 / period) : String.from("--")
    let cpu    = stats.cpuMs > 0 ? Format.toString("%{f1}", stats.jobsMs) : String.from("--")
    let gpu    = stats.gpuTimed ? Format.toString("%{f1}", stats.gpuMs) : String.from("--")
    return [{Format.toString("% fps", fps), .Bold}, {Format.toString("  CPU % ms  GPU % ms", cpu, gpu)}]
}

// What the HUD counts the cooking of.
internal enum ViewCook
{
    Shaders
    Environment
    Meshes
    Textures
}

// One step of the cooking of an asset.
internal enum ViewCookEvent
{
    Queued       // A cook was requested and waits to begin.
    Started      // A cook began and has not ended.
    Finished     // A cook that began ended.
    Failed       // A cook that began could not finish.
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
    }
}

// Key of the log group of the work that prepares the scene.
internal const PrepareGroup = "prepare"

// Key of the summary that remains visible while another preparation opens.
private const PrepareSummary = "prepare-summary"

// Milliseconds within which a group that opens again continues the one that closed, with its
// counts and its time: work that pauses between two requests still reads as one preparation.
internal const PrepareContinuation = 2000_u64

// Milliseconds the summary of a preparation without failure stays in the log.
internal const PrepareSummaryLifetime = 4000_u64

// The log group of the work that prepares the scene, while it lasts.
internal struct ViewPrepareGroup
{
    open:     bool
    openedAt: u64                   // Monotonic milliseconds when its work began.
    closedAt: u64                   // Monotonic milliseconds when it last closed; zero before.
    base:     [4] ViewCookCount     // Counts when its work began; its rows read the work since.
    last:     [4] ViewCookCount     // Counts when it last closed.
}

internal impl ViewPrepareGroup
{
    // Forgets the work of the previous scene, and closes the group without a summary.
    mtd reset(hud: maybe *DebugDraw.Hud)
    {
        if hud
        {
            if .open
            {
                hud.removeGroup(PrepareGroup)
            }

            hud.remove(.BottomRight, PrepareSummary)
        }

        .open     = false
        .openedAt = 0
        .closedAt = 0
        for index in .base.count
        {
            .base[index] = {}
            .last[index] = {}
        }
    }
}

// Shows the work since the group began: opens it at the first work, updates one row per kind of
// work, and closes it with a summary once nothing is queued or in progress.
internal func logViewCooks(hud: *DebugDraw.Hud, group: *ViewPrepareGroup, cooks: [..] const ViewCookCount)
{
    let now = Time.monotonicMilliseconds()
    if not group.open
    {
        var started = false
        for count, kind in cooks
        {
            let last = ref group.last[kind]
            started = started or
                      count.queued + count.cooking > 0 or
                      count.cooked > last.cooked or
                      count.failed > last.failed
        }

        if not started
        {
            return
        }

        if not group.closedAt or now - group.closedAt > PrepareContinuation
        {
            group.base     = group.last
            group.openedAt = now
        }

        group.open = true
        hud.openGroup(PrepareGroup, "Preparation")
    }

    var busy = false
    var done, failed: u32
    for kind in ViewCook
    {
        let index    = cast(u32, kind)
        let count    = ref cooks[index]
        let base     = ref group.base[index]
        var progress = DebugDraw.HudProgress{done: count.cooked - Math.min(count.cooked, base.cooked),
                                             failed: count.failed - Math.min(count.failed, base.failed),
                                             active: count.cooking}
        progress.total = progress.done + progress.failed + progress.active + count.queued
        busy           = busy or count.queued + count.cooking > 0
        done           += progress.done
        failed         += progress.failed
        if progress.total
        {
            hud.setProgress(PrepareGroup, cookKey(kind), cookName(kind), progress)
        }
    }

    if busy
    {
        return
    }

    // The group leaves a summary: a passing one when all went well, one to close otherwise.
    group.open     = false
    group.closedAt = now
    for count, index in cooks
    {
        group.last[index] = count
    }

    let seconds = cast(f32, now - group.openedAt) / 1000
    hud.removeGroup(PrepareGroup)
    if failed
    {
        let runs: [2] DebugDraw.HudRun = [{Format.toString("% done, % failed", done, failed), .Bold}, {Format.toString("  %{f1} s", seconds)}]
        hud.set(.BottomRight, PrepareSummary, DebugDraw.HudMessage{category: "Preparation", runs: runs, icon: .Warning, dismissible: true}, DebugDraw.Hud.Forever)
    }
    else
    {
        let runs: [2] DebugDraw.HudRun = [{Format.toString("% ready", done), .Bold}, {Format.toString("  %{f1} s", seconds)}]
        hud.set(.BottomRight, PrepareSummary, DebugDraw.HudMessage{category: "Preparation", runs: runs, icon: .Ready}, PrepareSummaryLifetime)
    }
}

// Key of the row of a preparation group that counts the cooking of `kind`.
internal func cookKey(kind: ViewCook)->string
{
    switch kind
    {
    case .Shaders:     return "shaders"
    case .Environment: return "environment"
    case .Meshes:      return "meshes"
    default:           return "textures"
    }
}

// Label of the row of a preparation group that counts the cooking of `kind`.
private func cookName(kind: ViewCook)->string
{
    switch kind
    {
    case .Shaders:     return "Shaders"
    case .Environment: return "Environment"
    case .Meshes:      return "Meshes"
    default:           return "Textures"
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
    default:                return ""
    }
}
