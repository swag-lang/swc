#global public

using Core, Core.Math

// Chooses the render scale of the frames to come from the time the last ones took, so that
// frames stay within [[Prism.ResolutionSettings.targetMs]] (std.prism.034).
//
// The cost of the scene passes grows with the pixels they shade, the square of the scale: a frame
// that took `t` milliseconds at scale `s` would take the target time at about
// `s * sqrt(target / t)`. The controller smooths the times it is given, then lowers the scale at
// once, to the step under that estimate, when frames take longer than the target; it raises the
// scale one step at a time, and only after [[Prism.DynamicResolution.RaiseFrames]] frames have had
// room for it with a margin, so that a scale near the budget does not oscillate. It ignores the
// times of its first [[Prism.DynamicResolution.SettleFrames]] frames, and as many after a change,
// which were measured before the change reached the GPU.
//
// The scale moves by [[Prism.DynamicResolution.Step]] down from the settings' largest scale, and
// stays within their bounds, so that the render size changes only when a step is crossed. A [[Prism.Renderer]] with
// [[Prism.ResolutionSettings.dynamic]] feeds its own controller; a program that measures its frames
// another way can run one and give its scale to [[Prism.Renderer.setRenderScale]].
struct DynamicResolution
{
    public readonly
    {
        scale: f32 = 1          // Render scale of the frames to come.
    }

    averageMs: f32              // Smoothed frame time at the current scale; zero for none yet.
    settle:    u32 = DynamicResolution.SettleFrames     // Frames whose time is ignored: the first ones, which compile pipelines, then those measured before a change.
    roomy:     u32              // Consecutive frames that had room for a larger scale.
}

impl DynamicResolution
{
    // Interval between the scales the controller chooses.
    const Step = 0.05_f32

    // Frames whose time is ignored after a change: those already in flight when it was made.
    const SettleFrames = 4_u32

    // Consecutive frames with room for a larger scale before the scale rises one step.
    const RaiseFrames = 30_u32

    // Share of the target time a raised scale must still fit in, so that it does not fall back.
    const Headroom = 0.85_f32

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
        .scale     = snapped(scale, settings)
        .averageMs = 0
        .settle    = SettleFrames
        .roomy     = 0
    }

    // Takes the time `frameMs` of a frame rendered at the current scale and moves the scale toward
    // the one that fits the target of `settings`; returns whether the scale changed.
    //
    // A scale outside the bounds or the steps of `settings`, as after they or the target's size
    // changed, is brought to them first. Without [[Prism.ResolutionSettings.dynamic]], or for a time that is not positive, the
    // scale stays.
    mtd update(frameMs: f32, settings: ResolutionSettings)->bool
    {
        let bounded = snapped(.scale, settings)
        if bounded != .scale
        {
            .reset(bounded, settings)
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

        .averageMs = .averageMs > 0 ? Math.lerp(.averageMs, frameMs, Smoothing) : frameMs

        // Over the budget: down at once to the step that fits.
        let target = settings.targetMs
        if .averageMs > target
        {
            .roomy = 0
            let high  = settings.clampScale(1)
            let lower = settings.clampScale(high - Math.ceil((high - .scale * Math.sqrt(target / .averageMs)) / Step) * Step)
            if lower >= .scale
            {
                return false
            }

            .reset(lower, settings)
            return true
        }

        // Within it: up one step, once frames have had room for it for a while.
        let higher = snapped(.scale + Step, settings)
        let fits   = .scale * Math.sqrt(target * Headroom / .averageMs) >= higher
        if higher <= .scale or not fits
        {
            .roomy = 0
            return false
        }

        .roomy += 1
        if .roomy < RaiseFrames
        {
            return false
        }

        .reset(higher, settings)
        return true
    }
}
