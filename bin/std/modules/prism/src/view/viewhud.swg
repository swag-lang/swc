#global public

using Core, Core.Math

// What a [[Prism.View]] tells over its frames, with [[Prism.View.setHud]].
//
// The view speaks for itself: it labels the render states that last, logs the work that holds up
// its frames, and reads its frame rate, all drawn by a [[Prism.DebugDraw.Hud]] it owns.
struct ViewHud
{
    public
    {
        visible:   bool = true             // Whether the view draws any text over its frames.
        labels:    bool = true             // The row of labels at the top left: the render states that last.
        log:       bool = true             // The work the view does at the bottom right, and how long the first frame took.
        frameRate: bool = true             // The frame rate and the CPU and GPU times at the bottom left; measures the frames.
        scale:     f32  = 1                // Pixels of the frame per logical pixel of the text, for dense displays.
        style:     DebugDraw.HudStyle      // Sizes in logical pixels, and colors.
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
}

// What the view's thread knows of the text it tells, between two frames.
internal struct ViewHudState
{
    settings:      ViewHud
    sceneAt:       u64      // Monotonic milliseconds when the scene being prepared was handed over; zero once its first frame showed.
    nextRateAt:    u64      // Monotonic milliseconds before the frame rate is read again.
    rateShown:     bool
}

internal impl ViewHudState
{
    // Milliseconds between two readings of the frame rate, so that it can be read.
    const RatePeriodMs = 250_u64

    // Labels the render states of the frame.
    mtd updateLabels(hud: *DebugDraw.Hud, settings: RenderSettings, players: [..] const AnimationPlayer)
    {
        if not .settings.visible or not .settings.labels
        {
            let none: Array!{DebugDraw.HudLabel}
            hud.setLabels(none.toSlice())
            return
        }

        var labels: Array!{DebugDraw.HudLabel}
        labels.add({String.from(settings.mode == .PathTraced ? "Path traced" : "Raster"), false})
        if settings.screenSpace.debugView != .None
        {
            labels.add({String.from(debugViewLabel(settings.screenSpace.debugView)), true})
        }

        if settings.neutralLighting
        {
            labels.add({String.from("Neutral lighting"), true})
        }

        for player in players where player.clip != NoAnimation
        {
            labels.add({String.from(player.paused ? "Paused" : "Animation"), true})
            break
        }

        hud.setLabels(labels.toSlice())
    }

    // Tells how long the first frame of a new scene took, then reads the frame rate.
    mtd updateReadings(hud: *DebugDraw.Hud, stats: *const FrameStats, rendered: bool)
    {
        let now = Time.monotonicMilliseconds()
        if rendered and .sceneAt
        {
            if .settings.visible and .settings.log
            {
                hud.post(.BottomRight, Format.toString("First frame in % ms", now - .sceneAt))
            }

            .sceneAt = 0
        }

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
            hud.set(.BottomLeft, FrameRateKey, frameRateText(stats), DebugDraw.Hud.Forever)
            .rateShown  = true
            .nextRateAt = now + RatePeriodMs
        }
    }
}

// Key of the line that reads the frame rate.
private const FrameRateKey = "frame-rate"

// Returns the frame cadence and the independently measured CPU and GPU durations, on one line.
internal func frameRateText(stats: *const FrameStats)->String
{
    let period = stats.recentFrame.samples ? stats.recentFrame.median : stats.frameMs
    let fps = period > 0 ? Format.toString("%{f1}", 1000 / period) : String.from("--")
    let cpu = stats.cpuMs > 0 ? Format.toString("%{f1}", stats.jobsMs) : String.from("--")
    let gpu = stats.gpuTimed ? Format.toString("%{f1}", stats.gpuMs) : String.from("--")
    return Format.toString("% fps  cpu % ms  gpu % ms", fps, cpu, gpu)
}

// Returns the line the view logs for one kind of work.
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
    Started      // A cook began and has not ended.
    Finished     // A cook that began ended.
    Cooked       // A cook began and ended at once.
    Found        // The cook cache held the asset.
}

// Assets of one kind cooked and found since the scene was set.
internal struct ViewCookCount
{
    cooking: u32     // Cooks in progress.
    cooked:  u32
    cached:  u32
}

// Key of the log line that counts the cooking of `kind`.
internal func cookKey(kind: ViewCook)->string
{
    switch kind
    {
    case .Shaders:     return "cook-shaders"
    case .Environment: return "cook-environment"
    case .Meshes:      return "cook-meshes"
    default:           return "cook-textures"
    }
}

// Returns the log line that counts the cooking of `kind`: what was cooked, what the cache held,
// and what is cooking now.
internal func cookText(kind: ViewCook, count: *const ViewCookCount)->String
{
    var name = "Textures"
    var verb = "cooked"
    switch kind
    {
    case .Shaders:
        name = "Shaders"
        verb = "compiled"
    case .Environment:
        name = "Environment"
        verb = "baked"
    case .Meshes:
        name = "Meshes"
    default:
        break
    }

    var text = Format.toString("%  % %  % cached", name, count.cooked, verb, count.cached)
    if count.cooking
    {
        text += Format.toString("  (% cooking)", count.cooking)
    }

    return text
}

private func debugViewLabel(view: ScreenSpaceDebugView)->string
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
