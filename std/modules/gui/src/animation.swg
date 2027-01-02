#global public

using Core, Pixel, Swag

// Reports how a finite animation ended.
enum AnimationResult
{
    Completed     // Reached the requested endpoint.
    Cancelled     // Stopped before reaching the requested endpoint.
}

// Selects the interpolation curve applied to normalized animation progress.
//
// The toolkit does not own its curves: a named easing is one shape of [[Core.Math.Curve]], and the
// scheduler evaluates it through that type like any curve an application authors itself. Set
// [[Gui.AnimationOptions.curve]] instead to drive a track with a shape that has no name here.
//
// The last five curves leave the zero-to-one interval on purpose: an anticipating or overshooting
// track passes beyond its endpoints before settling on them. Use them for position, scale, and
// other geometry that can travel past its target, and keep the first four for opacity and color,
// where an out-of-range value is clamped rather than seen.
alias AnimationEasing = Math.CurvePreset

// Selects which endpoint an animation starts from.
enum AnimationDirection
{
    Forward     // Runs from the supplied start value to the end value.
    Reverse     // Runs from the supplied end value to the start value.
}

// Selects the work invalidated after an animation update.
enum AnimationImpact
{
    Paint      // Repaints only the target window.
    Layout     // Reapplies the target's parent layout before repainting.
}

// Classifies an animation for reduced-motion policy.
enum AnimationMotion
{
    Decorative     // Completes immediately when reduced motion is active.
    Essential      // Continues because it communicates ongoing work or progress.
}

// Selects how an application resolves the system reduced-motion preference.
enum MotionPreference
{
    System      // Follows the platform client-area-animation preference.
    Full        // Enables decorative motion regardless of the platform preference.
    Reduced     // Completes decorative motion immediately.
}

// Identifies one independently retargetable animation property of a window.
//
// Use the same name for successive writes to one property. A replacement then starts from the
// value currently on screen rather than from its authored start value.
#[Swag.Opaque]
struct AnimationChannel
{
    internal value: u64
}

impl AnimationChannel
{
    // Creates a stable channel from an application-defined name.
    func from(name: string)->AnimationChannel => AnimationChannel{Hash.Crc64.compute(name) & 0x7FFF_FFFF_FFFF_FFFF}

    internal func fromPointer(value: *void)->AnimationChannel => AnimationChannel{cast(u64, value) | 0x8000_0000_0000_0000}
}

// Configures one finite animation track.
struct AnimationOptions
{
    public
    {
        delay:            Time.Duration                        // Non-negative time kept at the start value before progress begins.
        duration:         Time.Duration      = 150_ms          // Non-negative time of one play, between the start and end values.
        easing:           AnimationEasing    = .EaseInOut      // Named curve applied to normalized progress; ignored once `curve` is set.
        direction:        AnimationDirection = .Forward        // Endpoint from which the track starts.
        repeatCount:      u32 = 1                              // Number of successive plays; zero repeats until the track is cancelled.
        autoReverse:      bool                                 // Whether every second play runs back toward the value it started from.
        impact:           AnimationImpact    = .Paint          // Work invalidated by each update.
        motion:           AnimationMotion    = .Decorative     // Reduced-motion classification.
        preserveProgress: bool                                 // Whether retargeting keeps normalized progress.

        // Authored curve applied to normalized progress instead of `easing`.
        //
        // The scheduler borrows it rather than copying it, so it has to outlive every track it was
        // given to — a curve owned by the animated window, by its theme, or by the application all
        // qualify, and a temporary declared next to the call does not. Leave it `null` to use `easing`.
        #[Swag.View]
        curve: maybe *const Math.Curve
    }
}

// Identifies one scheduler-owned animation without retaining its target.
#[Swag.Opaque]
struct AnimationHandle
{
    internal id: u64
}

impl AnimationHandle
{
    // Reports whether this value names an animation that was started.
    mtd const isValid()->bool => .id != 0
}

// Callback invoked after an animation or one of its tracks ends.
alias AnimationCompletion      = func||(AnimationResult)

alias AnimationF32Update       = func||(*Wnd, f32)                // Receives the live target and current scalar value.
alias AnimationColorUpdate     = func||(*Wnd, Color)              // Receives the live target and current color value.
alias AnimationPointUpdate     = func||(*Wnd, Math.Point)         // Receives the live target and current point value.
alias AnimationVector4Update   = func||(*Wnd, Math.Vector4)       // Receives the live target and current vector value.
alias AnimationRectangleUpdate = func||(*Wnd, Math.Rectangle)     // Receives the live target and current rectangle value.

private enum AnimationValueKind
{
    F32
    Color
    Point
    Vector4
    Rectangle
}

private enum AnimationGroupKind
{
    Parallel
    Sequence
}

private struct AnimationTrack
{
    #[Swag.View]
    late target: *Wnd
    channel:     AnimationChannel
    options:     AnimationOptions
    kind:        AnimationValueKind
    step:        u32

    elapsedSeconds: f64
    finished:       bool

    fromF32, toF32, currentF32:                   f32
    fromColor, toColor, currentColor:             Math.Vector4
    fromPoint, toPoint, currentPoint:             Math.Point
    fromVector4, toVector4, currentVector4:       Math.Vector4
    fromRectangle, toRectangle, currentRectangle: Math.Rectangle

    updateF32:       maybe AnimationF32Update
    updateColor:     maybe AnimationColorUpdate
    updatePoint:     maybe AnimationPointUpdate
    updateVector4:   maybe AnimationVector4Update
    updateRectangle: maybe AnimationRectangleUpdate
    completion:      maybe AnimationCompletion
}

// Collects tracks that start together or one after another.
//
// Build the group, then transfer it to [[Gui.Animator.start]] with `#move`.
#[Swag.Opaque, Swag.NoCopy]
struct AnimationGroup
{
    kind:       AnimationGroupKind
    tracks:     ArrayPtr!{AnimationTrack}
    completion: maybe AnimationCompletion
}

private impl AnimationGroup
{
    mtd addTrack(target: *Wnd, channel: AnimationChannel, options: AnimationOptions, kind: AnimationValueKind)->*AnimationTrack
    {
        Swag.assert(target != null)
        Swag.assert(options.delay.seconds >= 0)
        Swag.assert(options.duration.seconds >= 0)
        let track = Memory.new!{AnimationTrack}()
        track.target  = target
        track.channel = channel
        track.options = options
        track.kind    = kind
        if .kind == .Sequence
        {
            track.step = cast(u32, .tracks.count)
        }

        .tracks.add(track)
        return track
    }
}

impl AnimationGroup
{
    // Creates a group whose tracks advance together.
    func concurrent()->AnimationGroup
    {
        var result: #returntype
        result.kind = .Parallel
        return result
    }

    // Creates a group whose tracks advance in insertion order.
    //
    // A track that repeats forever never releases its turn, so keep an endless track in a
    // parallel group or make it the last step.
    func sequence()->AnimationGroup
    {
        var result: #returntype
        result.kind = .Sequence
        return result
    }

    // Sets the callback invoked once after the complete group ends.
    mtd setCompletion(completion: maybe AnimationCompletion)
        where .completion keeps completion
    {
        .completion = completion
    }

    // Adds a scalar track.
    mtd addF32!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: f32, update: func||(*T, f32), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)
        where ends .tracks
    {
        let track = .addTrack(target, channel, options, .F32)
        track.fromF32, track.currentF32 = from
        track.toF32      = destination
        track.updateF32  = cast(AnimationF32Update, update)
        track.completion = completion
    }

    // Adds a color track, including alpha.
    mtd addColor!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: Color, update: func||(*T, Color), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)
        where ends .tracks
    {
        let track = .addTrack(target, channel, options, .Color)
        track.fromColor, track.currentColor = from.toVector4()
        track.toColor     = destination.toVector4()
        track.updateColor = cast(AnimationColorUpdate, update)
        track.completion  = completion
    }

    // Adds a two-dimensional point track.
    mtd addPoint!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: Math.Point, update: func||(*T, Math.Point), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)
        where ends .tracks
    {
        let track = .addTrack(target, channel, options, .Point)
        track.fromPoint, track.currentPoint = from
        track.toPoint     = destination
        track.updatePoint = cast(AnimationPointUpdate, update)
        track.completion  = completion
    }

    // Adds a four-component vector track.
    mtd addVector4!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: Math.Vector4, update: func||(*T, Math.Vector4), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)
        where ends .tracks
    {
        let track = .addTrack(target, channel, options, .Vector4)
        track.fromVector4, track.currentVector4 = from
        track.toVector4     = destination
        track.updateVector4 = cast(AnimationVector4Update, update)
        track.completion    = completion
    }

    // Adds a rectangle track.
    mtd addRectangle!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: Math.Rectangle, update: func||(*T, Math.Rectangle), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)
        where ends .tracks
    {
        let track = .addTrack(target, channel, options, .Rectangle)
        track.fromRectangle, track.currentRectangle = from
        track.toRectangle     = destination
        track.updateRectangle = cast(AnimationRectangleUpdate, update)
        track.completion      = completion
    }
}

private struct AnimationRun
{
    id:              u64
    currentStep:     u32
    cancelRequested: bool
    tracks:          ArrayPtr!{AnimationTrack}
    completion:      maybe AnimationCompletion
}

// Advances finite GUI animations and owns their callbacks until completion or cancellation.
#[Swag.Opaque, Swag.NoCopy]
struct Animator
{
    #[Swag.View]
    app:           maybe *Application
    animations:    ArrayPtr!{AnimationRun}
    nextId:        u64 = 1
    duringAdvance: bool
}

private impl Animator
{
    // Returns the value the track holds at normalized `progress`.
    //
    // An authored curve wins over the named one, and both are read through [[Core.Math.Curve]], so a
    // preview that plots either shape plots what the track will really do.
    func directedFactor(track: *AnimationTrack, progress: f32)->f32
    {
        let directed = track.options.direction == .Forward ? progress : 1 - progress
        if track.options.curve
        {
            return track.options.curve.evaluateNormalized(directed)
        }

        return Math.Curve.shared(track.options.easing).evaluateNormalized(directed)
    }

    // Returns the normalized progress a track holds once every play is over.
    //
    // A ping-pong track ends where it started whenever it plays an even number of times, and an
    // endless one is treated as even because that is the value it keeps returning to.
    func restProgress(track: *AnimationTrack)->f32
    {
        if not track.options.autoReverse
        {
            return 1
        }

        return track.options.repeatCount & 1 ? 1 : 0
    }

    // Returns the elapsed time at which a track stops advancing, or an unreachable time while it repeats forever.
    func totalSeconds(track: *AnimationTrack)->f64
    {
        if not track.options.repeatCount
        {
            return Swag.F64.Max
        }

        return track.options.delay.seconds + track.options.duration.seconds * cast(f64, track.options.repeatCount)
    }

    func isElapsed(track: *AnimationTrack)->bool => track.options.repeatCount != 0 and track.elapsedSeconds >= totalSeconds(track)

    func progress(track: *AnimationTrack)->f32
    {
        let delay = track.options.delay.seconds
        if track.elapsedSeconds <= delay
        {
            return 0
        }

        let duration = track.options.duration.seconds
        if duration <= 0
        {
            return restProgress(track)
        }

        // The last play holds its final frame instead of wrapping to the beginning again.
        let plays = (track.elapsedSeconds - delay) / duration
        var index = Math.floor(plays)
        if track.options.repeatCount and index > cast(f64, (track.options.repeatCount - 1))
        {
            index = cast(f64, (track.options.repeatCount - 1))
        }

        let local = Math.saturate(cast(f32, (plays - index)))
        if track.options.autoReverse and cast(u64, index) & 1
        {
            return 1 - local
        }

        return local
    }

    func lerpPoint(source, destination: Math.Point, factor: f32)->Math.Point => Math.Point{Math.lerp(source.x, destination.x, factor), Math.lerp(source.y, destination.y, factor)}

    func lerpRectangle(source, destination: Math.Rectangle, factor: f32)->Math.Rectangle
    {
        return Math.Rectangle{
            Math.lerp(source.x, destination.x, factor),
            Math.lerp(source.y, destination.y, factor),
            Math.lerp(source.width, destination.width, factor),
            Math.lerp(source.height, destination.height, factor)}
    }

    func lerpColor(source, destination: Math.Vector4, factor: f32)->Math.Vector4
    {
        var start = source
        var end   = destination
        if start.w == 0
        {
            start.x = end.x
            start.y = end.y
            start.z = end.z
        }

        if end.w == 0
        {
            end.x = start.x
            end.y = start.y
            end.z = start.z
        }

        return Math.Vector4.lerp(start, end, factor)
    }

    mtd applyImpact(track: *AnimationTrack)
    {
        if track.target.isPendingDestroy
        {
            return
        }

        if track.options.impact == .Layout
        {
            track.target.invalidateLayout()
            if track.target.parent
            {
                track.target.parent.applyLayout()
            }
            else
            {
                track.target.applyLayout()
            }
        }

        track.target.invalidate()
    }

    mtd applyTrack(track: *AnimationTrack, progress: f32)
    {
        let factor = directedFactor(track, progress)
        switch #complete track.kind
        {
        case .F32:
            track.currentF32 = Math.lerp(track.fromF32, track.toF32, factor)
            track.updateF32!(track.target, track.currentF32)

        case .Color:
            track.currentColor = lerpColor(track.fromColor, track.toColor, factor)
            track.updateColor!(track.target, Color.fromVector4(track.currentColor))

        case .Point:
            track.currentPoint = lerpPoint(track.fromPoint, track.toPoint, factor)
            track.updatePoint!(track.target, track.currentPoint)

        case .Vector4:
            track.currentVector4 = Math.Vector4.lerp(track.fromVector4, track.toVector4, factor)
            track.updateVector4!(track.target, track.currentVector4)

        case .Rectangle:
            track.currentRectangle = lerpRectangle(track.fromRectangle, track.toRectangle, factor)
            track.updateRectangle!(track.target, track.currentRectangle)
        }

        .applyImpact(track)
    }

    mtd completeTrack(track: *AnimationTrack, result: AnimationResult)
    {
        if track.finished
        {
            return
        }

        track.finished = true
        if track.completion
        {
            track.completion(result)
        }
    }

    mtd finishAt(index: u64, result: AnimationResult)
    {
        let run = unwrap .animations[index]
        .animations.removeAtOrdered(index)
        for track in run.tracks
        {
            if not track!.finished
            {
                .completeTrack(track, result)
            }
        }

        if run.completion
        {
            run.completion(result)
        }

        Memory.delete(run)
    }

    mtd findTrack(target: *Wnd, channel: AnimationChannel)->maybe *AnimationTrack
    {
        for run in .animations
        {
            for track in run!.tracks
            {
                let value = unwrap track
                if not value.finished and value.target == target and value.channel == channel
                {
                    return value
                }
            }
        }

        return null
    }

    mtd requestCancellation(target: *Wnd)
    {
        // The completion of one animation can end others: the list may have shrunk since the last step.
        for index in reversed(.animations.count) where index < .animations.count
        {
            let run     = unwrap .animations[index]
            var matches = false
            for track in run.tracks
            {
                if track!.target == target
                {
                    matches = true
                    break
                }
            }

            if not matches
            {
                continue
            }

            if .duringAdvance
            {
                run.cancelRequested = true
            }
            else
            {
                .finishAt(index, .Cancelled)
            }
        }
    }

    mtd requestCancellation(target: *Wnd, channel: AnimationChannel)
    {
        // The completion of one animation can end others: the list may have shrunk since the last step.
        for index in reversed(.animations.count) where index < .animations.count
        {
            let run     = unwrap .animations[index]
            var matches = false
            for track in run.tracks
            {
                let value = unwrap track
                if value.target != target
                {
                    continue
                }

                if value.channel != channel
                {
                    continue
                }

                matches = true
                break
            }

            if not matches
            {
                continue
            }

            if .duringAdvance
            {
                run.cancelRequested = true
            }
            else
            {
                .finishAt(index, .Cancelled)
            }
        }
    }

    // Starts `track` from the value `previous` shows on screen, keeping the endpoint it runs to.
    func restartFromCurrent(track, previous: *AnimationTrack)
    {
        switch #complete track.kind
        {
        case .F32:
            track.currentF32 = previous.currentF32
            if track.options.direction == .Forward
            {
                track.fromF32 = track.currentF32
            }
            else
            {
                track.toF32 = track.currentF32
            }

        case .Color:
            track.currentColor = previous.currentColor
            if track.options.direction == .Forward
            {
                track.fromColor = track.currentColor
            }
            else
            {
                track.toColor = track.currentColor
            }

        case .Point:
            track.currentPoint = previous.currentPoint
            if track.options.direction == .Forward
            {
                track.fromPoint = track.currentPoint
            }
            else
            {
                track.toPoint = track.currentPoint
            }

        case .Vector4:
            track.currentVector4 = previous.currentVector4
            if track.options.direction == .Forward
            {
                track.fromVector4 = track.currentVector4
            }
            else
            {
                track.toVector4 = track.currentVector4
            }

        case .Rectangle:
            track.currentRectangle = previous.currentRectangle
            if track.options.direction == .Forward
            {
                track.fromRectangle = track.currentRectangle
            }
            else
            {
                track.toRectangle = track.currentRectangle
            }
        }
    }

    mtd preserveCurrent(track, previous: *AnimationTrack)
    {
        let raw = progress(previous)
        if not track.options.preserveProgress or raw <= 0
        {
            restartFromCurrent(track, previous)
            return
        }

        track.elapsedSeconds = track.options.delay.seconds + raw * track.options.duration.seconds
        let factor = directedFactor(track, raw)
        if (track.options.direction == .Forward and factor >= 1) or
           (track.options.direction == .Reverse and factor <= 0)
        {
            track.elapsedSeconds = 0
            restartFromCurrent(track, previous)
            return
        }

        if track.options.direction == .Forward
        {
            let remaining = 1 - factor
            switch #complete track.kind
            {
            case .F32:
                track.currentF32 = previous.currentF32
                track.fromF32    = (track.currentF32 - factor * track.toF32) / remaining

            case .Color:
                track.currentColor = previous.currentColor
                track.fromColor    = (track.currentColor - track.toColor * factor) / remaining

            case .Point:
                track.currentPoint = previous.currentPoint
                track.fromPoint.x  = (track.currentPoint.x - factor * track.toPoint.x) / remaining
                track.fromPoint.y  = (track.currentPoint.y - factor * track.toPoint.y) / remaining

            case .Vector4:
                track.currentVector4 = previous.currentVector4
                track.fromVector4    = (track.currentVector4 - track.toVector4 * factor) / remaining

            case .Rectangle:
                track.currentRectangle     = previous.currentRectangle
                track.fromRectangle.x      = (track.currentRectangle.x - factor * track.toRectangle.x) / remaining
                track.fromRectangle.y      = (track.currentRectangle.y - factor * track.toRectangle.y) / remaining
                track.fromRectangle.width  = (track.currentRectangle.width - factor * track.toRectangle.width) / remaining
                track.fromRectangle.height = (track.currentRectangle.height - factor * track.toRectangle.height) / remaining
            }

            return
        }

        switch #complete track.kind
        {
        case .F32:
            track.currentF32 = previous.currentF32
            track.toF32      = (track.currentF32 - (1 - factor) * track.fromF32) / factor

        case .Color:
            track.currentColor = previous.currentColor
            track.toColor      = (track.currentColor - track.fromColor * (1 - factor)) / factor

        case .Point:
            track.currentPoint = previous.currentPoint
            track.toPoint.x    = (track.currentPoint.x - (1 - factor) * track.fromPoint.x) / factor
            track.toPoint.y    = (track.currentPoint.y - (1 - factor) * track.fromPoint.y) / factor

        case .Vector4:
            track.currentVector4 = previous.currentVector4
            track.toVector4      = (track.currentVector4 - track.fromVector4 * (1 - factor)) / factor

        case .Rectangle:
            track.currentRectangle   = previous.currentRectangle
            track.toRectangle.x      = (track.currentRectangle.x - (1 - factor) * track.fromRectangle.x) / factor
            track.toRectangle.y      = (track.currentRectangle.y - (1 - factor) * track.fromRectangle.y) / factor
            track.toRectangle.width  = (track.currentRectangle.width - (1 - factor) * track.fromRectangle.width) / factor
            track.toRectangle.height = (track.currentRectangle.height - (1 - factor) * track.fromRectangle.height) / factor
        }
    }

    mtd advanceRun(run: *AnimationRun, deltaSeconds: f64)->bool
    {
        var stepDelta = deltaSeconds
        for
        {
            var hasStep       = false
            var stepDone      = true
            var stepRemainder = Swag.F64.Max
            for trackIt in run.tracks
            {
                let track = unwrap trackIt
                if track.finished or track.step != run.currentStep
                {
                    continue
                }

                hasStep = true
                track.elapsedSeconds += stepDelta
                .applyTrack(track, progress(track))
                if isElapsed(track)
                {
                    stepRemainder = Math.min(stepRemainder, Math.max(track.elapsedSeconds - totalSeconds(track), 0))
                    .completeTrack(track, .Completed)
                }
                else
                {
                    stepDone = false
                }

                if run.cancelRequested
                {
                    return false
                }
            }

            if hasStep and not stepDone
            {
                return false
            }

            var nextStep = Swag.U32.Max
            for track in run.tracks where not track!.finished
            {
                nextStep = Math.min(nextStep, track.step)
            }

            if nextStep == Swag.U32.Max
            {
                return true
            }

            run.currentStep = nextStep
            stepDelta       = hasStep ? stepRemainder : 0
        }
    }

    mtd startTrack(track: *AnimationTrack)
    {
        let previous = .findTrack(track.target, track.channel)
        if previous and previous.kind == track.kind
        {
            .preserveCurrent(track, previous)
        }
    }
}

impl Animator
{
    // Transfers a configured group to the scheduler and returns its non-owning handle.
    //
    // A group containing a detached, pending-destruction, or ordinarily hidden target is cancelled
    // without being registered and returns an invalid handle. A page retained only to paint the
    // outgoing half of [[Gui.Animator.transitionPage]] remains a valid presentation target.
    mtd start(group: #move AnimationGroup)->AnimationHandle
        where .app keeps group
        where ends .animations
    {
        if group.tracks.isEmpty()
        {
            return {}
        }

        for track in group.tracks
        {
            let target = track!.target
            if target.isPendingDestroy or
               (target.wndFlags.has(.Hidden) and not target.paintsWhenHidden) or
               not target.surface
            {
                for cancelledTrack in group.tracks
                {
                    .completeTrack(unwrap cancelledTrack, .Cancelled)
                }

                if group.completion
                {
                    group.completion(.Cancelled)
                }

                return {}
            }
        }

        let first = unwrap group.tracks[0]
        if not .app
        {
            .app = first.target.app()
        }

        for track in group.tracks
        {
            Swag.assert(track!.target.app() == .app)
            .startTrack(track)
        }

        // Retargeting one channel cancels its old group as one coherent operation.
        for track in group.tracks
        {
            .requestCancellation(track!.target, track.channel)
        }

        let run = Memory.new!{AnimationRun}()
        run.id         = .nextId
        run.tracks     = #move group.tracks
        run.completion = group.completion
        .nextId        += 1
        .animations.add(run)

        let handle  = AnimationHandle{run.id}
        let reduced = .app.isReducedMotion()
        if reduced
        {
            for trackIt in run.tracks
            {
                let track = unwrap trackIt
                if track.options.motion != .Decorative
                {
                    continue
                }

                // Reduced motion wants the state a loop settles on, not one of its plays, so a
                // ping-pong track is collapsed to the pair that returns it to where it began.
                track.options.repeatCount = track.options.autoReverse ? 2 : 1
                track.elapsedSeconds      = totalSeconds(track)
            }
        }

        let oldDuringAdvance = .duringAdvance
        .duringAdvance = true
        let done = .advanceRun(run, 0)
        .duringAdvance = oldDuringAdvance
        if run.cancelRequested
        {
            for index in .animations.count where .animations[index] == run
            {
                .finishAt(index, .Cancelled)
                break
            }
        }
        else if done
        {
            for index in .animations.count where .animations[index] == run
            {
                .finishAt(index, .Completed)
                break
            }
        }

        return handle
    }

    // Starts one scalar track.
    mtd animateF32!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: f32, update: func||(*T, f32), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)->AnimationHandle
        where ends .animations
    {
        var group = AnimationGroup.concurrent()
        group.addF32(target, channel, from, destination, update, options, completion)
        return .start(#move group)
    }

    // Starts one color track.
    //
    // Use [[Gui.Animator.animateColorBorrowed]] when a callback writes either endpoint.
    mtd animateColor!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: Color, update: func||(*T, Color), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)->AnimationHandle
        where ends .animations
    {
        var group = AnimationGroup.concurrent()
        group.addColor(target, channel, from, destination, update, options, completion)
        return .start(#move group)
    }

    // Starts one color track from explicitly borrowed endpoints.
    //
    // The endpoints are stored in the track before callbacks run, and their pointers are not
    // retained. An update or completion callback may therefore write either original endpoint.
    mtd animateColorBorrowed!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: *const Color, update: func||(*T, Color), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)->AnimationHandle
        where ends .animations
    {
        var group = AnimationGroup.concurrent()
        group.addColor(target, channel, deref from, deref destination, update, options, completion)
        return .start(#move group)
    }

    // Starts one point track.
    //
    // Use [[Gui.Animator.animatePointBorrowed]] when a callback writes either endpoint.
    mtd animatePoint!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: Math.Point, update: func||(*T, Math.Point), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)->AnimationHandle
        where ends .animations
    {
        var group = AnimationGroup.concurrent()
        group.addPoint(target, channel, from, destination, update, options, completion)
        return .start(#move group)
    }

    // Starts one point track from explicitly borrowed endpoints.
    //
    // The endpoints are stored in the track before callbacks run, and their pointers are not
    // retained. An update or completion callback may therefore write either original endpoint.
    mtd animatePointBorrowed!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: *const Math.Point, update: func||(*T, Math.Point), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)->AnimationHandle
        where ends .animations
    {
        var group = AnimationGroup.concurrent()
        group.addPoint(target, channel, deref from, deref destination, update, options, completion)
        return .start(#move group)
    }

    // Starts one four-component vector track.
    //
    // Use [[Gui.Animator.animateVector4Borrowed]] when a callback writes either endpoint.
    mtd animateVector4!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: Math.Vector4, update: func||(*T, Math.Vector4), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)->AnimationHandle
        where ends .animations
    {
        var group = AnimationGroup.concurrent()
        group.addVector4(target, channel, from, destination, update, options, completion)
        return .start(#move group)
    }

    // Starts one four-component vector track from explicitly borrowed endpoints.
    //
    // The endpoints are stored in the track before callbacks run, and their pointers are not
    // retained. An update or completion callback may therefore write either original endpoint.
    mtd animateVector4Borrowed!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: *const Math.Vector4, update: func||(*T, Math.Vector4), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)->AnimationHandle
        where ends .animations
    {
        var group = AnimationGroup.concurrent()
        group.addVector4(target, channel, deref from, deref destination, update, options, completion)
        return .start(#move group)
    }

    // Starts one rectangle track.
    //
    // Use [[Gui.Animator.animateRectangleBorrowed]] when a callback writes either endpoint.
    mtd animateRectangle!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: Math.Rectangle, update: func||(*T, Math.Rectangle), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)->AnimationHandle
        where ends .animations
    {
        var group = AnimationGroup.concurrent()
        group.addRectangle(target, channel, from, destination, update, options, completion)
        return .start(#move group)
    }

    // Starts one rectangle track from explicitly borrowed endpoints.
    //
    // The endpoints are stored in the track before callbacks run, and their pointers are not
    // retained. An update or completion callback may therefore write either original endpoint.
    mtd animateRectangleBorrowed!{T is Wnd}(target: *T, channel: AnimationChannel, from, destination: *const Math.Rectangle, update: func||(*T, Math.Rectangle), options: AnimationOptions = {}, completion: maybe AnimationCompletion = null)->AnimationHandle
        where ends .animations
    {
        var group = AnimationGroup.concurrent()
        group.addRectangle(target, channel, deref from, deref destination, update, options, completion)
        return .start(#move group)
    }

    // Cancels an active animation and reports `Cancelled` to unfinished callbacks.
    mtd cancel(handle: AnimationHandle)
    {
        if not handle.isValid()
        {
            return
        }

        for index in .animations.count
        {
            if .animations[index]!.id != handle.id
            {
                continue
            }

            if .duringAdvance
            {
                .animations[index]!.cancelRequested = true
            }
            else
            {
                .finishAt(index, .Cancelled)
            }

            return
        }
    }

    // Reports whether a handle still names an active animation.
    mtd const isActive(handle: AnimationHandle)->bool
    {
        if not handle.isValid()
        {
            return false
        }

        for run in .animations where run!.id == handle.id
        {
            return true
        }

        return false
    }

    // Reports whether one target property currently has a scheduled animation.
    mtd const isActive(target: *Wnd, channel: AnimationChannel)->bool
    {
        for run in .animations
        {
            for track in run!.tracks
            {
                let value = unwrap track
                if not value.finished and value.target == target and value.channel == channel
                {
                    return true
                }
            }
        }

        return false
    }

    // Completes every active animation at its requested endpoint.
    mtd finishAll()
    {
        while not .animations.isEmpty()
        {
            let run = unwrap .animations[0]

            // Endpoint callbacks can cancel or replace their own animation. Keep its storage
            // alive until the callback and its paint invalidation have returned.
            let wasAdvancing = .duringAdvance
            .duringAdvance = true
            for track in run.tracks
            {
                if run.cancelRequested
                {
                    break
                }

                let value = unwrap track
                if value.finished
                {
                    continue
                }

                .applyTrack(value, restProgress(value))
                if run.cancelRequested
                {
                    break
                }

                .completeTrack(value, .Completed)
            }

            .duringAdvance = wasAdvancing
            .finishAt(0, run.cancelRequested ? .Cancelled : .Completed)
        }
    }

    // Returns the number of groups currently owned by the scheduler.
    mtd const activeCount()->u64 => .animations.count

    internal mtd advance(deltaSeconds: f32)
    {
        // A completion can end other animations or start some, and the list is in the order of the
        // identifiers. Following them reaches each animation of this pass once.
        let endId = .nextId
        var index = 0_u64
        while index < .animations.count and .animations[index]!.id < endId
        {
            let run = unwrap .animations[index]
            let id  = run.id

            .duringAdvance = true
            let done = not run.cancelRequested and .advanceRun(run, deltaSeconds)
            .duringAdvance = false
            if run.cancelRequested or done
            {
                .finishAt(index, run.cancelRequested ? .Cancelled : .Completed)
            }

            // The first animation that follows this one, wherever it stands now.
            index = Math.min(index + 1, .animations.count)
            while index and .animations[index - 1]!.id > id
            {
                index -= 1
            }
        }
    }

    internal mtd cancelTarget(target: *Wnd)
    {
        .requestCancellation(target)
    }

    internal mtd cancel(target: *Wnd, channel: AnimationChannel)
    {
        .requestCancellation(target, channel)
    }

    internal mtd finishDecorative()
    {
        for index in reversed(.animations.count) where index < .animations.count
        {
            // As in 'finishAll', a callback can cancel the animation that calls it.
            let run          = unwrap .animations[index]
            let wasAdvancing = .duringAdvance
            .duringAdvance = true
            for track in run.tracks where not run.cancelRequested
            {
                let value = unwrap track
                if value.finished or value.options.motion == .Essential
                {
                    continue
                }

                .applyTrack(value, restProgress(value))
                if not run.cancelRequested
                {
                    .completeTrack(value, .Completed)
                }
            }

            let done = not run.cancelRequested and .advanceRun(run, 0)
            .duringAdvance = wasAdvancing

            // The pass that is advancing the animations ends this one when it reaches it.
            if not wasAdvancing and (done or run.cancelRequested)
            {
                .finishAt(index, run.cancelRequested ? .Cancelled : .Completed)
            }
        }
    }

    internal mtd cancelAll()
    {
        while not .animations.isEmpty()
        {
            .finishAt(.animations.count - 1, .Cancelled)
        }
    }

    // Replaces one visible page with another using a covered cross-fade and horizontal arrival.
    //
    // Logical visibility changes immediately, so hit testing, layout, and keyboard focus follow
    // the final page throughout the decorative transition. The outgoing page fades out under
    // the incoming page until the handoff completes, so the page area is never empty.
    // `direction` is normally `1` for forward navigation and `-1` for backward navigation.
    mtd transitionPage(outgoing: maybe *Wnd, incoming: *Wnd, direction = 1_f32)->AnimationHandle
        where ends .animations
    {
        Swag.assert(incoming != null)
        if outgoing == incoming
        {
            incoming.show()
            incoming.resetPresentation()
            return {}
        }

        if outgoing
        {
            outgoing.hide()
            outgoing.setPaintWhenHidden(true, behindSiblings: true)
        }

        incoming.show()
        incoming.parent?.applyLayout()

        let metrics = incoming.themeMetrics()
        let offset  = Math.Point{metrics.motion_PageOffset * (direction < 0 ? -1 : 1), 0}
        incoming.setPresentationOpacity(0)
        incoming.setPresentationOffset(offset)

        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(metrics.motion_PageSeconds)
        options.easing   = .EaseOut

        var group = AnimationGroup.concurrent()
        if outgoing
        {
            group.addF32(outgoing, AnimationChannel.from("Gui.Page.Opacity"), 1, 0, func(wnd, value) { wnd.setPresentationOpacity(value) }, options)
        }

        group.addF32(incoming, AnimationChannel.from("Gui.Page.Opacity"), 0, 1, func(wnd, value) { wnd.setPresentationOpacity(value) }, options)
        group.addPoint(incoming, AnimationChannel.from("Gui.Page.Offset"), offset, {}, func(wnd, value) { wnd.setPresentationOffset(value) }, options)
        group.setCompletion(func|outgoing, incoming|(_)
        {
            if outgoing
            {
                let wnd = outgoing
                if not wnd.isPendingDestroy
                {
                    wnd.resetPresentation()
                    wnd.setPaintWhenHidden(false)
                }
            }

            if not incoming.isPendingDestroy
            {
                incoming.resetPresentation()
            }
        })
        return .start(#move group)
    }

    // Shows `target` immediately and fades its picture in without changing its presentation offset.
    // If it was fading out, starts at its current opacity. Respects reduced motion.
    mtd fadeIn(target: *Wnd, duration: Time.Duration, easing: AnimationEasing = .EaseOut)->AnimationHandle
        where ends .animations
    {
        Swag.assert(target != null)
        let opacity = AnimationChannel.from("Gui.Float.Opacity")
        discard .showForArrival(target, opacity)
        return .animateF32(target, opacity, target.presentationOpacity, 1, func(wnd, value) { wnd.setPresentationOpacity(value) }, {duration: duration, easing: easing})
    }

    private mtd showForArrival(target: *Wnd, opacity: AnimationChannel)->bool
    {
        let fading = .isActive(target, opacity)
        target.setPaintWhenHidden(false)
        target.show()
        if not fading
        {
            target.setPresentationOpacity(0)
        }

        return fading
    }

    // Shows `target` the way a floating surface arrives: its picture fades in while it settles from `travel` into place.
    //
    // The window is shown at once, so layout, hit testing and the keyboard reach it immediately;
    // only what is seen arrives, over [[Gui.ThemeMetrics.motion_PageSeconds]] and decelerating.
    // `travel` is where the picture starts relative to its place: a sheet against the right edge
    // starts a little to the right of it. A surface still fading out arrives from what is on
    // screen rather than from nothing.
    mtd arrive(target: *Wnd, travel: Math.Point = {})->AnimationHandle
        where ends .animations =>
            .arrive(target, travel, Time.Duration.fromSeconds(target.themeMetrics().motion_PageSeconds), .EaseOut)

    // Shows a floating surface with the supplied duration and easing, respecting reduced motion.
    mtd arrive(target: *Wnd, travel: Math.Point, duration: Time.Duration, easing: AnimationEasing)->AnimationHandle
        where ends .animations
    {
        Swag.assert(target != null)
        let opacity = AnimationChannel.from("Gui.Float.Opacity")
        let offset  = AnimationChannel.from("Gui.Float.Offset")
        if not .showForArrival(target, opacity)
        {
            target.setPresentationOffset(travel)
        }

        var options: AnimationOptions
        options.duration = duration
        options.easing   = easing

        var group = AnimationGroup.concurrent()
        group.addF32(target, opacity, target.presentationOpacity, 1, func(wnd, value) { wnd.setPresentationOpacity(value) }, options)
        group.addPoint(target, offset, target.presentationOffset, {}, func(wnd, value) { wnd.setPresentationOffset(value) }, options)
        group.setCompletion(func|target|(result)
        {
            if result == .Completed and not target.isPendingDestroy
            {
                target.resetPresentation()
            }
        })
        return .start(#move group)
    }

    // Hides `target` the way a floating surface leaves: it is gone at once for the hand and the keyboard, and its picture fades out.
    //
    // The fade takes [[Gui.ThemeMetrics.motion_LeaveSeconds]], without travel. A hidden window
    // that is not fading is left as it is. Set `keepActivities` to let the timers and the queued
    // events of the window continue, like [[Gui.Wnd.hide]].
    mtd leave(target: *Wnd, keepActivities = false)->AnimationHandle
        where ends .animations =>
            .leave(target, Time.Duration.fromSeconds(target.themeMetrics().motion_LeaveSeconds), .Linear, keepActivities)

    // Hides a floating surface with the supplied duration and easing, respecting reduced motion.
    mtd leave(target: *Wnd, duration: Time.Duration, easing: AnimationEasing, keepActivities = false)->AnimationHandle
        where ends .animations
    {
        Swag.assert(target != null)
        if not target.isLocallyVisible()
        {
            return {}
        }

        target.hide(keepActivities)
        target.setPaintWhenHidden(true)

        var options: AnimationOptions
        options.duration = duration
        options.easing   = easing

        return .animateF32(target,
                           AnimationChannel.from("Gui.Float.Opacity"),
                           target.presentationOpacity,
                           0,
                           func(wnd, value)
                           {
                               wnd.setPresentationOpacity(value)
                           },
                           options,
                           func|target|(result)
                           {
                               if not target.isPendingDestroy and (result == .Completed or not target.isLocallyVisible())
                               {
                                   target.setPaintWhenHidden(false)
                                   target.resetPresentation()
                               }
                           })
    }

    // Animates one layout-managed window to a new preferred height.
    //
    // The parent lays the window out again on every frame of the track. When the track ends, the
    // reached height becomes the [[Gui.Wnd.preferredSize]] height of the window, so a cancelled
    // track keeps the height it had reached.
    mtd animateLayoutHeight(target: *Wnd, height: f32)->AnimationHandle
        where ends .animations
    {
        Swag.assert(target != null)
        Swag.assert(height >= 0)
        let from = target.position.height
        if from == height
        {
            target.preferredSize.y = height
            return {}
        }

        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(target.themeMetrics().motion_PanelSeconds)
        options.easing   = .EaseInOut
        options.impact   = .Layout

        return .animateF32(target,
                           AnimationChannel.from("Gui.Layout.Height"),
                           from,
                           height,
                           func(wnd, value)
                           {
                               wnd.resize(wnd.position.width, value, false)
                           },
                           options,
                           func|target, height|(result)
                           {
                               if target.isPendingDestroy
                               {
                                   return
                               }

                               target.preferredSize.y = result == .Completed ? height : target.position.height
                               target.invalidateLayout()
                               target.parent?.applyLayout()
                           })
    }
}
