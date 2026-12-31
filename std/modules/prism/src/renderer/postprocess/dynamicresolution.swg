#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// Chooses a bounded render scale from recent frame times.
//
// The cost of the scene passes grows with the pixels they shade, the square of the scale: a frame
// that took `t` milliseconds at scale `s` would take the target time at about
// `s * sqrt(target / t)`. The renderer first deducts measured output-sized work from both
// the target and the frame time. The controller lowers the scale only after consecutive frames exceed
// [[Prism.ResolutionSettings.targetMs]]. The renderer allows a longer transient during fast
// camera motion to preserve detail while temporal reconstruction has less usable history.
// The scale rises one step at a time when the next step fits with a margin. It ignores the
// times of its first [[Prism.DynamicResolution.SettleFrames]] frames, and as many after a change,
// which were measured before the change reached the GPU.
//
// The scale moves by [[Prism.DynamicResolution.Step]] down from the settings' largest scale, and
// stays within their bounds, so that the render size changes only when a step is crossed. A [[Prism.Renderer]] with
// [[Prism.ResolutionSettings.dynamic]] feeds its own controller from GPU timings. Without
// GPU timings a program can supply its own measurements to [[Prism.DynamicResolution.update]]
// and give the scale to [[Prism.Renderer.setRenderScale]].
struct DynamicResolution
{
    public readonly
    {
        scale: f32 = 1     // Render scale of the frames to come.
    }

    averageMs           : f32     // Smoothed frame time during recovery.
    averageOutputMs     : f32     // Smoothed output-sized work from the same frames.
    settle              : u32 = DynamicResolution.SettleFrames     // Frames whose time is ignored.
    roomy               : u32     // Consecutive frames that had room for a larger scale.
    overBudget          : u32
    fastestOverMs       : f32
    fastestOverOutputMs : f32
    motionFrames        : u32
    previousEye         : Vector3
    previousBack        : Vector3
    previousRight       : Vector3
    previousFov         : f32
    outputPixels        : f64     // Area of the last output used by the renderer.
    resizePixels        : f64     // Scene pixel budget carried through consecutive resizes until timings settle.
    detail              : FrameDetail
    reducedForTime      : bool
}

// Keep the projection used by mesh cuts and texture mips independent of the
// render grid. Vertex work can still dominate at the smallest render size.
internal struct FrameDetail
{
    scale:   f32 = 1
    fastest: f32
    over:    u32
    roomy:   u32
    settle:  u32 = DynamicResolution.SettleFrames
}

internal impl FrameDetail
{
    mtd observe(ms, target: f32, extent: u32, moving: bool)
    {
        if not extent or not Math.isFinite(ms) or ms <= 0 or not Math.isFinite(target) or target <= 0
        {
            return
        }

        if .settle
        {
            // The feedback delay should not last seconds during a growing workload.
            // After a reduction, count the target intervals consumed by the GPU.
            if .scale < 1 and ms > target
            {
                .settle -= cast(u32, Math.min(ms / target, cast(f32, .settle)))
            }
            else
            {
                .settle -= 1
            }

            return
        }

        if ms > target
        {
            .roomy = 0
            .fastest = .over ? Math.min(.fastest, ms) : ms
            .over += 1
            // Reject an isolated spike. When even the faster frame costs several
            // target intervals, react without waiting for more missed intervals.
            if .over < 2 or cast(f32, .over) * .fastest < (moving ? 8.0_f32 : 3.0_f32) * target
            {
                return
            }

            .over = 0
            let ratio = Math.sqrt(target / .fastest)
            .scale = Math.max(1.0_f32 / extent, .scale * ratio)
        }
        else
        {
            .over = 0
            if .scale >= 1 or ms >= target * DynamicResolution.Headroom
            {
                .roomy = 0
                return
            }

            .roomy += 1
            if .roomy < DynamicResolution.RaiseFrames
            {
                return
            }

            .roomy = 0
            .scale = Math.min(1, .scale * Math.min(2, Math.sqrt(target * DynamicResolution.Headroom / ms)))
        }

        .settle = DynamicResolution.SettleFrames
    }
}

impl DynamicResolution
{
    // Interval between the scales the controller chooses.
    const Step = 0.05_f32

    // Frames whose time is ignored after a change: those already in flight when it was made.
    const SettleFrames = 4_u32

    // Consecutive frames with room for a larger scale. A large margin halves this wait.
    const RaiseFrames = 12_u32

    // Share of the target time a raised scale must still fit in, so that it does not fall back.
    const Headroom = 0.93_f32

    // Weight of a new frame time in the smoothed one.
    const Smoothing = 0.25_f32

    // Returns `scale` rounded to the nearest whole number of [[Prism.DynamicResolution.Step]]s
    // below the largest scale of `settings`, within its bounds: the smallest scale of `settings`
    // for a scale at or below it.
    func snapped(scale: f32, settings: ResolutionSettings)->f32
    {
        let high = settings.clampScale(1)
        let low  = settings.clampScale(0)
        if scale <= low
        {
            return low
        }

        return settings.clampScale(high - Math.round((high - scale) / Step) * Step)
    }

    // Places the scale at `scale`, snapped to the steps within the bounds of `settings`, and
    // forgets the frame times measured so far.
    mtd reset(scale: f32, settings: ResolutionSettings)
    {
        .setScale(snapped(scale, settings))
        .detail = {}
        .reducedForTime = false
        .outputPixels = 0
        .previousFov  = 0
        .motionFrames = 0
    }

    // Updates the scale from one measurement in milliseconds and returns whether it changed.
    //
    // The controller first enforces the bounds and steps of `settings`. It ignores nonpositive
    // measurements and holds the scale when [[Prism.ResolutionSettings.dynamic]] is off.
    // Three consecutive overruns confirm a drop. During fast camera motion the renderer
    // requires eight and limits the drop to one step. The recovery wait halves when the
    // estimated time at the next step fits within 75% of the budget.
    mtd update(frameMs: f32, settings: ResolutionSettings)->bool
        => .updateMeasured(frameMs, 0, settings)
}

internal impl DynamicResolution
{
    // Updates from a timed frame whose output-sized passes retain their cost when the scale changes.
    mtd updateMeasured(frameMs, outputMs: f32, settings: ResolutionSettings)->bool
    {
        let bounded = snapped(.scale, settings)
        if bounded != .scale
        {
            .setScale(bounded)
            return true
        }

        if not settings.dynamic or not Math.isFinite(frameMs) or frameMs <= 0 or settings.targetMs <= 0
        {
            return false
        }

        if .settle
        {
            .settle -= 1
            return false
        }

        .resizePixels = 0
        let target = settings.targetMs
        let fixed  = Math.isFinite(outputMs) ? Math.clamp(outputMs, 0, frameMs) : 0
        if frameMs > target
        {
            // Even the fastest frame in the run must justify the drop. A single
            // upload or pipeline stall cannot determine the size of the next grid.
            .roomy           = 0
            .averageMs       = 0
            .averageOutputMs = 0
            if not .overBudget or frameMs < .fastestOverMs
            {
                .fastestOverMs       = frameMs
                .fastestOverOutputMs = fixed
            }

            .overBudget += 1
            if .overBudget < (.motionFrames ? 8 : 3)
            {
                return false
            }

            .overBudget = 0
            let sceneMs = .fastestOverMs - .fastestOverOutputMs
            if sceneMs <= 0
            {
                return false
            }

            let sceneBudget = Math.max(target - .fastestOverOutputMs, 0)
            var lower = stepAtMost(.scale * Math.sqrt(sceneBudget / sceneMs), settings)
            if .motionFrames
            {
                lower = Math.max(lower, snapped(.scale - Step, settings))
            }

            if lower >= .scale
            {
                return false
            }

            .setScale(lower)
            .reducedForTime = true
            return true
        }

        .overBudget = 0
        let weight  = .averageMs > 0 ? Smoothing : 1
        .averageMs       = Math.lerp(.averageMs, frameMs, weight)
        .averageOutputMs = Math.lerp(.averageOutputMs, fixed, weight)
        let higher  = snapped(.scale + Step, settings)
        let ratio   = higher / .scale
        let sceneMs = .averageMs - .averageOutputMs
        let nextMs  = .averageOutputMs + sceneMs * ratio * ratio
        if higher <= .scale or nextMs > target * Headroom
        {
            .roomy = 0
            return false
        }

        .roomy += 1
        let waitFrames = nextMs <= target * 0.75 ? RaiseFrames / 2 : RaiseFrames
        if .roomy < waitFrames
        {
            return false
        }

        .setScale(higher)
        .reducedForTime = higher < settings.clampScale(1)
        return true
    }
}

private impl DynamicResolution
{
    func stepAtMost(scale: f32, settings: ResolutionSettings)->f32
    {
        let high = settings.clampScale(1)
        return settings.clampScale(high - Math.ceil((high - scale) / Step) * Step)
    }

    mtd setScale(scale: f32)
    {
        .scale           = scale
        .averageMs       = 0
        .averageOutputMs = 0
        .settle          = SettleFrames
        .roomy           = 0
        .overBudget      = 0
        .resizePixels = 0
    }
}

internal impl DynamicResolution
{
    // Estimate motion as a share of the vertical field of view, using the
    // target distance for translation. Keep the guard for timings in flight.
    mtd observeCamera(camera: OrbitCamera)
    {
        let back = camera.axes().back
        let eye  = camera.target + back * camera.distance

        // An orthographic view has no angle: its height at the target stands for one.
        let fov = camera.isOrthographic() ? camera.halfHeight * 2 / camera.distance : camera.verticalFov.radians
        .observePose(eye, back, {}, camera.distance, fov)
    }

    mtd observePose(eye, back, right: Vector3, distance, fov: f32)
    {
        if .previousFov > 0
        {
            let angle = fov * 0.025
            let step  = angle * distance
            if (back - .previousBack).lengthSquared() > angle * angle or
               (right - .previousRight).lengthSquared() > angle * angle or
               (eye - .previousEye).lengthSquared() > step * step or
               Math.abs(fov - .previousFov) > angle
            {
                .motionFrames = SettleFrames + 1
            }
            else if .motionFrames
            {
                .motionFrames -= 1
            }
        }

        .previousEye   = eye
        .previousBack  = back
        .previousRight = right
        .previousFov   = fov
    }

    // Carries the scene pixel budget to a new output size and waits for fresh GPU timings.
    mtd resize(width, height: u32, settings: ResolutionSettings)->bool
    {
        let previousPixels = .outputPixels
        .outputPixels = settings.dynamic ? cast(f64, width) * height : 0
        if .outputPixels == 0
        {
            .resizePixels = 0
            return false
        }

        if previousPixels == 0 or .outputPixels == previousPixels
        {
            return false
        }

        // Keep the original estimate during a drag so rounding down does not compound.
        let pixels = .resizePixels > 0 ? .resizePixels : previousPixels * .scale * .scale
        let scale  = cast(f32, Math.sqrt(pixels / .outputPixels))
        .setScale(stepAtMost(scale, settings))
        .resizePixels = pixels
        return true
    }
}
