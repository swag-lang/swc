#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// Unit of the duration of a crossfade between two levels of detail
// ([[Prism.Renderer.setMeshLevelFade]]).
enum LevelFadeUnit
{
    Seconds     // Elapsed display time, from the host or measured by the renderer.
    Frames      // Frames drawn: the fade spans the same number of frames whatever their rate.
}

// How a draw of a primitive with levels of detail shows them in one frame: one level, or two
// during a crossfade, `next` drawing the share `fade` of the pixels and `level` the rest.
internal struct LevelChoice
{
    level: u32     // Level within the primitive, finest first.
    next:  u32 = NoLevel     // Level it fades toward; `NoLevel` outside a crossfade.
    fade:  f32     // Share of the pixels `next` draws, from zero to one.
}

// Where one draw stands between levels of detail, kept from frame to frame.
internal struct LevelTransition
{
    shown:      u32     // Level the draw shows, or fades from.
    target:     u32     // Level it fades toward; `shown` when it does not.
    progress:   f32     // Share of the pixels `target` draws.
    frame:      u64     // Last frame that drew it.
    generation: u32     // Owner of the instance slot.
}

// The levels of detail the draws of a renderer show, and their crossfades (std.prism.024).
//
// Each draw of a primitive with levels (an instance and a primitive) keeps the level it shows.
// A frame asks each draw for the coarsest resident level whose error covers at most the pixels
// allowed: a finer one is taken at once, a coarser one only when its error stays within a
// smaller share of them (`hysteresis`), so a draw near a threshold does not flicker between
// two levels. A change starts a crossfade: both levels are drawn, each discarding the pixels
// of the other through the same screen dither, the incoming one taking a growing share over
// `duration`. A change back during a crossfade reverses it from where it stands; a finer level
// than the one it fades toward waits until it ends once the target has drawn pixels, and that
// fade advances faster while the finer level waits.
// A level whose error covers `PlainError` times the pixels allowed is left without a crossfade. A draw no frame drew is forgotten, and starts at its level when seen
// again: its change happened off screen. A level evicted during a crossfade ends it at once.
#[Swag.NoCopy]
internal struct LevelFades
{
    transitions: HashTable!{u64, LevelTransition}     // By instance, then primitive.
    stale:       Array!{u64}        // Keys of the transitions to forget, kept between frames.
    clock:       Time.Stopwatch     // Time since the previous frame, for `.Seconds`.
    frameSeconds: f32 = -1         // Display time from the pacing mode or the host. A negative value uses the clock.
    duration:    f32 = 0.25         // Length of a crossfade, in `unit`; zero switches at once.
    unit:        LevelFadeUnit = .Seconds
    hysteresis:  f32 = 0.25     // Share of the allowed error a coarser level must stay under, below one.
    frame:       u64            // Current frame, counted from one.
    step:        f32 = 1        // Progress a crossfade makes in the current frame.
    fading:      u32            // Draws of the current frame in a crossfade.
}

internal impl LevelFades
{
    // Longest time between two frames that a crossfade advances by, so that a hitch does not
    // skip it.
    const MaxFrameTime = 0.1_f32

    // Times the pixels allowed that the error of a level may cover before a change to a finer
    // level skips its crossfade.
    const PlainError = 4_f32

    // Starts a frame: the progress of its crossfades, and the draws the previous frame did not
    // draw forgotten.
    mtd beginFrame()
        where ends .stale
    {
        .frame  += 1
        .fading = 0
        var elapsed = 1_f32
        if .unit == .Seconds
        {
            elapsed = .clock.isRunning() ? Math.min(cast(f32, .clock.elapsedMicroseconds()) / 1_000_000, MaxFrameTime) : 0
            if .frameSeconds >= 0 and .clock.isRunning()
            {
                elapsed = .frameSeconds
            }

            .clock.restart()
        }

        .step = .duration > 0 ? elapsed / .duration : 1
        .stale.clear()
        for key, value in .transitions where value.frame + 1 < .frame
        {
            .stale.add(key)
        }

        for key in .stale
        {
            .transitions.remove(key)
        }
    }

    // Returns what the draw `key` shows this frame, for a primitive of `levels`, finest first,
    // those from `resident` on being on the GPU, where one of its local units covers `scale`
    // pixels and a level's error may cover `allowed` of them.
    mtd advance(key: u64, levels: [..] const GpuMeshLevel, resident: u32, scale, allowed: f32, generation: u32 = 0)->LevelChoice
        where ends .transitions
    {
        let found = .transitions.tryFind(key)

        // A replacement pack can publish fewer levels than the previous layout.
        if not found or
           found.value.generation != generation or
           found.value.shown >= levels.count or
           found.value.target >= levels.count
        {
            let level = chooseLevel(levels, resident, NoLevel, scale, allowed, .hysteresis)
            let fresh = LevelTransition{shown: level, target: level, frame: .frame, generation}
            if found
            {
                found.value = fresh
            }
            else
            {
                discard .transitions.add(key, fresh)
            }

            return {level: level}
        }

        let t = ref found.value
        if t.frame == .frame
        {
            return choiceOf(t)
        }

        t.frame = .frame

        // An evicted level leaves at once: the crossfade ends on the level that remains.
        if t.target < resident
        {
            t.target   = t.shown
            t.progress = 0
        }

        if t.shown < resident
        {
            t.shown    = t.target >= resident ? t.target : chooseLevel(levels, resident, NoLevel, scale, allowed, .hysteresis)
            t.target   = t.shown
            t.progress = 0
        }

        // The level a crossfade goes to is the one the hysteresis holds.
        let wanted        = chooseLevel(levels, resident, t.target, scale, allowed, .hysteresis)
        let coarsestDrawn = t.progress > 0 ? Math.max(t.shown, t.target) : t.shown
        let tooCoarse     = wanted < coarsestDrawn and levels[coarsestDrawn].error * scale > allowed * PlainError
        if allowed == 0 or .duration <= 0 or tooCoarse
        {
            t.shown    = wanted
            t.target   = wanted
            t.progress = 0
        }
        else if t.target == t.shown
        {
            if wanted != t.shown
            {
                t.target   = wanted
                t.progress = 0
            }
        }
        else if wanted == t.shown
        {
            t.shown    = t.target
            t.target   = wanted
            t.progress = 1 - t.progress
        }
        else if wanted < t.target and t.progress <= 0
        {
            // Retarget only while the incoming level has no pixels yet.
            t.target = wanted
        }

        if t.target != t.shown
        {
            // Clear the outgoing level sooner when a finer one is waiting for its draw.
            t.progress += wanted < t.target ? 3 * .step : .step
            if t.progress >= 1
            {
                t.shown    = t.target
                t.progress = 0
            }
        }

        if t.target != t.shown
        {
            .fading += 1
        }

        return choiceOf(t)
    }

    // Returns what transition `t` draws.
    func choiceOf(t: *const LevelTransition)->LevelChoice
    {
        // Both signs of zero mean full coverage to the shader. Keep the
        // pending target in the transition until it covers a nonzero area.
        if t.target == t.shown or t.progress <= 0
        {
            return {level: t.shown}
        }

        return {level: t.shown, next: t.target, fade: t.progress}
    }

    // Forgets every draw.
    mtd clear()
        where ends .transitions
    {
        .transitions.clear()
        .fading = 0
    }
}

// Returns the level, among `levels` finest first, that a draw showing `current` (`NoLevel` for
// none) shows where one local unit covers `scale` pixels and a level's error may cover
// `allowed` of them, those from `resident` on being the only ones on the GPU.
//
// The finest level the screen needs is the coarsest resident one whose error stays within
// `allowed`; a draw takes it when it is finer than its current level. It moves to a coarser one
// only when that level's error stays within `allowed * (1 - hysteresis)`: between the two, the
// current level stays, so a draw at a threshold does not switch back and forth.
internal func chooseLevel(levels: [..] const GpuMeshLevel, resident, current: u32, scale, allowed, hysteresis: f32)->u32
{
    let finest = coarsestWithin(levels, resident, scale, allowed)
    if current == NoLevel or current < resident or current >= levels.count or finest < current
    {
        return finest
    }

    let coarser = coarsestWithin(levels, resident, scale, allowed * (1 - hysteresis))
    return coarser > current ? coarser : current
}

// Returns the coarsest of `levels` from `resident` on, in the run from `resident` whose errors
// cover at most `allowed` pixels where a local unit covers `scale`; `resident` when even the
// next one covers more.
internal func coarsestWithin(levels: [..] const GpuMeshLevel, resident: u32, scale, allowed: f32)->u32
{
    let coarsest = cast(u32, levels.count - 1)
    var level    = Math.min(resident, coarsest)
    while allowed > 0 and level < coarsest and levels[level + 1].error * scale <= allowed
    {
        level += 1
    }

    return level
}
