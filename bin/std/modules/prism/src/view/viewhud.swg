#global public

using Core, Core.Math

// What a [[Prism.View]] tells over its frames, with [[Prism.View.setHud]].
//
// A [[Prism.DebugDraw.Hud]] owned by the view shows active modes, work, and measured frame times.
struct ViewHud
{
    public
    {
        visible:   bool = true            // Whether the view draws any text over its frames.
        modes:     bool = true            // The top-left panel of active render and animation modes.
        log:       bool = true            // Actual work and first-frame timing in the bottom-right panel.
        frameRate: bool = true            // The frame rate and the CPU and GPU times at the bottom left; measures the frames.
        scale:     f32  = 1               // Pixels of the frame per logical pixel of the text, for dense displays.
        style:     DebugDraw.HudStyle     // Sizes in logical pixels, and colors.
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
    settings:   ViewHud
    sceneAt:    u64     // Monotonic milliseconds when the scene being prepared was handed over; zero once its first frame showed.
    nextRateAt: u64     // Monotonic milliseconds before the frame rate is read again.
    rateShown:  bool
    modes:      [3] string = ["", "", ""]
}

internal impl ViewHudState
{
    // Milliseconds between two readings of the frame rate, so that it can be read.
    const RatePeriodMs = 250_u64

    // Replaces the top-left rows when the active modes change.
    mtd updateModes(hud: *DebugDraw.Hud, settings: RenderSettings, players: [..] const AnimationPlayer)
    {
        var modes: [3] string = ["", "", ""]
        if .settings.visible and .settings.modes
        {
            modes[0] = debugViewName(settings.screenSpace.debugView)
            if settings.neutralLighting
            {
                modes[1] = "Neutral lighting"
            }

            for player in players where player.clip != NoAnimation
            {
                modes[2] = player.paused ? "Animation paused" : "Animation playing"
                break
            }
        }

        for text, index in modes where text != .modes[index]
        {
            .modes = modes
            hud.clear(.TopLeft)
            const Keys: [3] string = ["debug-view", "lighting", "animation"]

            // The first active mode is closest to the top edge.
            for slot in reversed(modes.count) where modes[slot].count
            {
                hud.set(.TopLeft, Keys[slot], modes[slot], DebugDraw.Hud.Forever)
            }

            return
        }
    }

    // Tells how long the first frame of a new scene took, then reads the frame rate.
    mtd updateReadings(hud: *DebugDraw.Hud, stats: *const FrameStats, rendered: bool)
    {
        let now = Time.monotonicMilliseconds()
        if rendered and .sceneAt
        {
            if .settings.visible and .settings.log
            {
                let runs: [1] DebugDraw.HudRun = [{Format.toString("% ms", now - .sceneAt), .Bold}]
                hud.post(.BottomRight, DebugDraw.HudMessage{category: "First frame", runs: runs, icon: .Ready})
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
    Started      // A cook began and has not ended.
    Finished     // A cook that began ended.
    Failed       // A cook that began could not finish.
}

// Counts resource preparation for one kind of asset in the current scene.
public struct ViewCookCount
{
    public
    {
        cooking: u32     // Cooks in progress.
        cooked:  u32     // Cooks completed successfully.
        failed:  u32     // Cooks that ended in an error.
    }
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

// Updates the categorized entry for a kind of work as cooking progresses.
internal func logViewCook(hud: *DebugDraw.Hud, kind: ViewCook, count: *const ViewCookCount)
{
    var name = "Textures"
    var verb = "cooked"
    var icon = DebugDraw.HudIcon.Textures
    switch kind
    {
    case .Shaders:
        name = "Shaders"
        verb = "compiled"
        icon = .Shaders

    case .Environment:
        name = "Environment"
        verb = "baked"
        icon = .Environment

    case .Meshes:
        name = "Meshes"
        icon = .Meshes

    default:
        break
    }

    var runs: Array!{DebugDraw.HudRun}
    if count.cooked
    {
        runs.add(DebugDraw.HudRun{Format.toString("%", count.cooked), .Bold})
        runs.add({Format.toString(" %", verb)})
    }

    if count.failed
    {
        if not runs.isEmpty()
        {
            runs.add({String.from("  ")})
        }

        runs.add(DebugDraw.HudRun{Format.toString("% failed", count.failed), .Bold})
        icon = .Error
    }

    if count.cooking
    {
        if not runs.isEmpty()
        {
            runs.add({String.from("  ")})
        }

        let action = kind == .Environment ? "baking" : "cooking"
        runs.add(DebugDraw.HudRun{Format.toString("% %", count.cooking, action), .Italic})
    }

    if not runs.isEmpty()
    {
        hud.set(.BottomRight, cookKey(kind), DebugDraw.HudMessage{category: name, runs: runs.toSlice(), icon: icon})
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
