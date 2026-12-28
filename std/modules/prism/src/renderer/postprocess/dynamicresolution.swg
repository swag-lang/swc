#global public

using Core, Core.Math

// Chooses a bounded render scale from recent frame times.
//
// The cost of the scene passes grows with the pixels they shade, the square of the scale: a frame
// that took `t` milliseconds at scale `s` would take the target time at about
// `s * sqrt(target / t)`. The controller lowers the scale only after consecutive frames exceed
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

    averageMs:     f32     // Smoothed frame time during recovery.
    settle:        u32 = DynamicResolution.SettleFrames     // Frames whose time is ignored.
    roomy:         u32     // Consecutive frames that had room for a larger scale.
    overBudget:    u32
    fastestOverMs: f32
    motionFrames:  u32
    previousEye:   Vector3
    previousBack:  Vector3
    previousRight: Vector3
    previousFov:   f32
    outputPixels:  f64     // Area of the last output used by the renderer.
    resizePixels:  f64     // Scene pixel budget carried through consecutive resizes until timings settle.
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
    {
        let bounded = snapped(.scale, settings)
        if bounded != .scale
        {
            .setScale(bounded)
            return true
        }

        if not settings.dynamic or frameMs <= 0 or settings.targetMs <= 0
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
        if frameMs > target
        {
            // Even the fastest frame in the run must justify the drop. A single
            // upload or pipeline stall cannot determine the size of the next grid.
            .roomy         = 0
            .averageMs     = 0
            .fastestOverMs = .overBudget ? Math.min(.fastestOverMs, frameMs) : frameMs
            .overBudget    += 1
            if .overBudget < (.motionFrames ? 8 : 3)
            {
                return false
            }

            .overBudget = 0
            var lower = stepAtMost(.scale * Math.sqrt(target / .fastestOverMs), settings)
            if .motionFrames
            {
                lower = Math.max(lower, snapped(.scale - Step, settings))
            }

            if lower >= .scale
            {
                return false
            }

            .setScale(lower)
            return true
        }

        .overBudget = 0
        .averageMs  = .averageMs > 0 ? Math.lerp(.averageMs, frameMs, Smoothing) : frameMs
        let higher = snapped(.scale + Step, settings)
        let ratio  = higher / .scale
        let nextMs = .averageMs * ratio * ratio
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
        .scale        = scale
        .averageMs    = 0
        .settle       = SettleFrames
        .roomy        = 0
        .overBudget   = 0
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
