#global private

using Swag, Core, Pixel

var AnimationTestF32:       f32
var AnimationTestF32B:      f32
var AnimationTestPoint:     Math.Point
var AnimationTestVector:    Math.Vector4
var AnimationTestRectangle: Math.Rectangle
var AnimationTestColor:     Math.Vector4
var AnimationTestResult:    AnimationResult
var AnimationTestCompleted: u32

func animationSetF32(_: *Wnd, value: f32)
{
    AnimationTestF32 = value
}

func animationSetF32B(_: *Wnd, value: f32)
{
    AnimationTestF32B = value
}

func animationSetPoint(_: *Wnd, value: Math.Point)
{
    AnimationTestPoint = value
}

func animationSetVector(_: *Wnd, value: Math.Vector4)
{
    AnimationTestVector = value
}

func animationSetRectangle(_: *Wnd, value: Math.Rectangle)
{
    AnimationTestRectangle = value
}

func animationSetColor(_: *Wnd, value: Color)
{
    AnimationTestColor = value.toVector4()
}

func animationCompleted(result: AnimationResult)
{
    AnimationTestResult    = result
    AnimationTestCompleted += 1
}

// Returns the options of a linear track that runs for one second.
func linearSecond()->AnimationOptions
{
    var result: #returntype
    result.duration = 1000_ms
    result.easing   = .Linear
    return result
}

// A departing floating surface still composites above the opaque document under it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    defer host.shutdown()
    host.setReducedMotion(false)

    let document = Wnd.create!{Wnd}(ref host.root, {0, 0, 320, 200})
    document.backgroundStyle = .View
    let overlay = FloatingPanel.create(ref host.root, {80, 40, 160, 120})
    let shown   = host.render().pixelColor(160, 100)
    discard host.app.animator.leave(overlay)
    Swag.require(not overlay.isLocallyVisible())
    Swag.require(host.root.windowAt(160, 100) == document)
    host.advanceAnimations(host.theme.metrics.motion_LeaveSeconds * 0.5)
    let leaving = host.render().pixelColor(160, 100)
    host.finishAnimations()
    let resting = host.render().pixelColor(160, 100)
    Swag.require(leaving != resting and leaving != shown)

    discard host.app.animator.arrive(overlay)
    host.advanceAnimations(host.theme.metrics.motion_PageSeconds * 0.5)
    let arriving = host.render().pixelColor(160, 100)
    Swag.require(arriving != resting and arriving != shown)
    host.finishAnimations()
    Swag.require(host.render().pixelColor(160, 100) == shown)
}

// A scroll endpoint can cancel its own glide while clamping to a streamed viewport. Finishing
// animations must retain the callback's track until its update and invalidation have returned.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    host.setReducedMotion(false)
    let target  = Wnd.create!{Wnd}(ref host.root)
    let channel = AnimationChannel.from("test.cancel.endpoint")
    AnimationTestCompleted = 0
    let handle = host.app.animator.animateF32(target,
                                              channel,
                                              0,
                                              1,
                                              func(wnd, value)
                                              {
                                                  if value == 1
                                                  {
                                                      wnd.app().animator.cancel(wnd, AnimationChannel.from("test.cancel.endpoint"))
                                                  }
                                              },
                                              linearSecond(),
                                              ref animationCompleted)
    host.finishAnimations()
    Swag.require(not host.app.animator.isActive(handle) and host.app.animator.activeCount() == 0)
    Swag.require(AnimationTestCompleted == 1 and AnimationTestResult == .Cancelled)
}

// Typed parallel tracks sample deterministically at 0, 50, and 100 percent.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200, 1.5)
    host.setReducedMotion(false)

    let target  = Wnd.create!{Wnd}(ref host.root)
    let options = linearSecond()
    AnimationTestCompleted = 0
    var group = AnimationGroup.concurrent()
    group.addF32(target, AnimationChannel.from("test.scalar"), 0, 10, ref animationSetF32, options)
    group.addColor(target, AnimationChannel.from("test.color"), Argb.Black, Argb.White, ref animationSetColor, options)
    group.addPoint(target, AnimationChannel.from("test.point"), {}, {10, 20}, ref animationSetPoint, options)
    group.addVector4(target, AnimationChannel.from("test.vector"), {}, {2, 4, 6, 8}, ref animationSetVector, options)
    group.addRectangle(target, AnimationChannel.from("test.rectangle"), {}, {10, 20, 30, 40}, ref animationSetRectangle, options)
    group.setCompletion(ref animationCompleted)
    let handle = host.app.animator.start(#move group)

    Swag.require(handle.isValid() and host.app.animator.isActive(handle))
    Swag.require(AnimationTestF32 == 0 and AnimationTestPoint == Math.Point{})

    host.advanceAnimations(0.5)
    Swag.require(Math.isEqualEpsilon(AnimationTestF32, 5, 0.001))
    Swag.require(AnimationTestPoint == Math.Point{5, 10})
    Swag.require(AnimationTestVector == Math.Vector4{1, 2, 3, 4})
    Swag.require(AnimationTestRectangle == {5, 10, 15, 20})
    Swag.require(Math.isEqualEpsilon(AnimationTestColor.x, 0.5, 0.01))

    host.advanceAnimations(0.5)
    Swag.require(AnimationTestF32 == 10 and AnimationTestPoint == Math.Point{10, 20})
    Swag.require(not host.app.animator.isActive(handle) and host.app.animator.activeCount() == 0)
    Swag.require(AnimationTestCompleted == 1 and AnimationTestResult == .Completed)
    Swag.require(host.app.frameEvents.isEmpty())
    discard host.render()
}

// Delay, easing, and reverse direction share the same normalized clock.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    host.setReducedMotion(false)

    let target = Wnd.create!{Wnd}(ref host.root)
    var options: AnimationOptions
    options.delay    = 250_ms
    options.duration = 1000_ms
    options.easing   = .EaseIn
    discard host.app.animator.animateF32(target, AnimationChannel.from("test.easing"), 0, 8, ref animationSetF32, options)
    host.advanceAnimations(0.25)
    Swag.require(AnimationTestF32 == 0)
    host.advanceAnimations(0.5)
    Swag.require(Math.isEqualEpsilon(AnimationTestF32, 1, 0.001))
    host.finishAnimations()
    Swag.require(AnimationTestF32 == 8)

    options.delay     = {}
    options.direction = .Reverse
    discard host.app.animator.animateF32(target, AnimationChannel.from("test.reverse"), 2, 10, ref animationSetF32, options)
    Swag.require(AnimationTestF32 == 10)
    host.finishAnimations()
    Swag.require(AnimationTestF32 == 2)
}

// Retargeting begins at the on-screen value rather than the new authored source.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    host.setReducedMotion(false)

    let target  = Wnd.create!{Wnd}(ref host.root)
    let channel = AnimationChannel.from("test.retarget")
    let options = linearSecond()
    discard host.app.animator.animateF32(target, channel, 0, 100, ref animationSetF32, options)
    host.advanceAnimations(0.25)
    Swag.require(AnimationTestF32 == 25)

    discard host.app.animator.animateF32(target, channel, 0, 200, ref animationSetF32, options)
    Swag.require(AnimationTestF32 == 25)
    host.advanceAnimations(0.5)
    Swag.require(Math.isEqualEpsilon(AnimationTestF32, 112.5, 0.001))
}

// Parallel and sequence groups have distinct advancement contracts.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    host.setReducedMotion(false)

    let first   = Wnd.create!{Wnd}(ref host.root)
    let second  = Wnd.create!{Wnd}(ref host.root)
    let options = linearSecond()
    AnimationTestF32B = -1

    var sequence = AnimationGroup.sequence()
    sequence.addF32(first, AnimationChannel.from("test.sequence.first"), 0, 10, ref animationSetF32, options)
    sequence.addF32(second, AnimationChannel.from("test.sequence.second"), 0, 20, ref animationSetF32B, options)
    discard host.app.animator.start(#move sequence)
    host.advanceAnimations(1)
    Swag.require(AnimationTestF32 == 10 and AnimationTestF32B == 0)
    host.advanceAnimations(0.5)
    Swag.require(AnimationTestF32B == 10)
    host.finishAnimations()
    Swag.require(AnimationTestF32B == 20)

    AnimationTestF32, AnimationTestF32B = -1
    sequence = AnimationGroup.sequence()
    sequence.addF32(first, AnimationChannel.from("test.sequence.overflow.first"), 0, 10, ref animationSetF32, options)
    sequence.addF32(second, AnimationChannel.from("test.sequence.overflow.second"), 0, 20, ref animationSetF32B, options)
    discard host.app.animator.start(#move sequence)
    host.advanceAnimations(1.5)
    Swag.require(AnimationTestF32 == 10 and AnimationTestF32B == 10)
}

// Hiding or destroying a target cancels its tracks and reports cancellation once.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    host.setReducedMotion(false)
    AnimationTestCompleted = 0

    let target = Wnd.create!{Wnd}(ref host.root)
    let handle = host.app.animator.animateF32(target, AnimationChannel.from("test.lifetime"), 0, 10, ref animationSetF32, linearSecond(), ref animationCompleted)
    target.hide()
    Swag.require(not host.app.animator.isActive(handle))
    Swag.require(AnimationTestCompleted == 1 and AnimationTestResult == .Cancelled)

    target.show()
    discard host.app.animator.animateF32(target, AnimationChannel.from("test.destroy"), 0, 10, ref animationSetF32, linearSecond(), ref animationCompleted)
    target.destroy()
    Swag.require(host.app.animator.activeCount() == 0)
    Swag.require(AnimationTestCompleted == 2 and AnimationTestResult == .Cancelled)
}

// Reduced motion completes decoration immediately but leaves essential feedback on the clock.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    let target = Wnd.create!{Wnd}(ref host.root)

    discard host.app.animator.animateF32(target, AnimationChannel.from("test.reduced"), 0, 10, ref animationSetF32, linearSecond())
    Swag.require(AnimationTestF32 == 10 and host.app.animator.activeCount() == 0)

    var options = linearSecond()
    options.motion = .Essential
    let handle = host.app.animator.animateF32(target, AnimationChannel.from("test.essential"), 0, 10, ref animationSetF32, options)
    Swag.require(host.app.animator.isActive(handle) and AnimationTestF32 == 0)
    host.finishAnimations()
}

// A cancelled color blend can resume from its visible value after the target is shown again.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    host.setReducedMotion(false)
    let target = Wnd.create!{Wnd}(ref host.root)

    var blend: BlendColor
    blend.apply(target, Argb.Black)
    blend.apply(target, Argb.White)
    host.advanceAnimations(0.05)
    let interrupted = blend.cur()
    Swag.require(interrupted != Color.fromArgb(Argb.Black) and interrupted != Color.fromArgb(Argb.White))

    target.hide()
    Swag.require(host.app.animator.activeCount() == 0)
    target.show()
    blend.apply(target, Argb.White)
    Swag.require(host.app.animator.activeCount() == 1)
    host.finishAnimations()
    Swag.require(blend.cur() == Color.fromArgb(Argb.White))
}

// Theme and DPI changes do not detach a live track from its target or reset its progress.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    host.setReducedMotion(false)
    let target  = Wnd.create!{Wnd}(ref host.root)
    let channel = AnimationChannel.from("test.environment")

    discard host.app.animator.animatePoint(target, channel, {}, {100, 50}, ref animationSetPoint, linearSecond())
    host.advanceAnimations(0.3)
    let before = AnimationTestPoint
    host.surface.setDpiScaleRaw(1.75)
    host.notify(.ThemeChanged)
    Swag.require(host.app.animator.isActive(target, channel))
    Swag.require(AnimationTestPoint == before)
    host.advanceAnimations(0.7)
    Swag.require(AnimationTestPoint == Math.Point{100, 50})
}

// Every curve starts at zero and lands on one; only the named ones leave the interval.
#test
{
    for curve in [AnimationEasing.Linear, .EaseIn, .EaseOut, .EaseInOut, .EaseInBack, .EaseOutBack, .EaseInOutBack, .EaseOutElastic, .EaseOutBounce]
    {
        var easing = curve
        Swag.require(Math.isEqualEpsilon(easing.evaluate(0), 0, 0.001))
        Swag.require(Math.isEqualEpsilon(easing.evaluate(1), 1, 0.001))

        // Progress outside the interval is clamped, never extrapolated.
        Swag.require(easing.evaluate(-3) == easing.evaluate(0))
        Swag.require(easing.evaluate(4) == easing.evaluate(1))
    }

    var linear = AnimationEasing.Linear
    Swag.require(Math.isEqualEpsilon(linear.evaluate(0.25), 0.25, 0.001))

    // An overshooting curve is chosen for exactly that: it leaves the interval and comes back.
    var back = AnimationEasing.EaseOutBack
    Swag.require(back.evaluate(0.7) > 1)

    var anticipate = AnimationEasing.EaseInBack
    Swag.require(anticipate.evaluate(0.3) < 0)

    // A bounce lands and rebounds without ever passing its endpoint.
    var bounce = AnimationEasing.EaseOutBounce
    for step in 21
    {
        let value = bounce.evaluate(cast(f32, step) / 20)
        Swag.require(value >= 0 and value <= 1.001)
    }
}

// An authored curve drives a track in place of a named one, which is how a shape the toolkit does
// not name reaches an animation.
#test
{
    // Half the travel is held, then covered in a straight line. No preset draws that, and the
    // named easing left in the options is there to be ignored.
    var curve: Math.Curve
    discard curve.addKey(0, 0, .Constant)
    discard curve.addKey(0.5, 0, .Linear)
    discard curve.addKey(1, 1, .Linear)

    var host: Testing.HeadlessHost
    host.setup(200, 120)
    host.setReducedMotion(false)

    let target = Wnd.create!{Wnd}(ref host.root)
    var options: AnimationOptions
    options.duration = 1000_ms
    options.easing   = .EaseOutBounce
    options.curve    = ref curve

    discard host.app.animator.animateF32(target, AnimationChannel.from("test.curve"), 0, 100, ref animationSetF32, options)
    Swag.require(AnimationTestF32 == 0)
    host.advanceAnimations(0.25)
    Swag.require(AnimationTestF32 == 0)
    host.advanceAnimations(0.5)
    Swag.require(Math.isEqualEpsilon(AnimationTestF32, 50, 0.001))
    host.finishAnimations()
    Swag.require(AnimationTestF32 == 100)
}

// A repeating track replays its curve and holds the endpoint of its last play.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    host.setReducedMotion(false)

    let target  = Wnd.create!{Wnd}(ref host.root)
    var options = linearSecond()
    options.repeatCount    = 3
    AnimationTestCompleted = 0
    let handle = host.app.animator.animateF32(target, AnimationChannel.from("test.repeat"), 0, 10, ref animationSetF32, options, ref animationCompleted)

    host.advanceAnimations(0.5)
    Swag.require(AnimationTestF32 == 5)

    // Each play restarts the curve instead of continuing past its end value.
    host.advanceAnimations(1)
    Swag.require(AnimationTestF32 == 5 and host.app.animator.isActive(handle))
    host.advanceAnimations(1)
    Swag.require(AnimationTestF32 == 5)

    host.advanceAnimations(0.5)
    Swag.require(AnimationTestF32 == 10)
    Swag.require(not host.app.animator.isActive(handle))
    Swag.require(AnimationTestCompleted == 1 and AnimationTestResult == .Completed)
}

// A ping-pong track runs its odd plays backwards and settles where it started.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    host.setReducedMotion(false)

    let target  = Wnd.create!{Wnd}(ref host.root)
    var options = linearSecond()
    options.repeatCount = 2
    options.autoReverse = true
    let handle = host.app.animator.animateF32(target, AnimationChannel.from("test.pingpong"), 0, 10, ref animationSetF32, options)

    host.advanceAnimations(0.75)
    Swag.require(Math.isEqualEpsilon(AnimationTestF32, 7.5, 0.001))
    host.advanceAnimations(0.5)
    Swag.require(Math.isEqualEpsilon(AnimationTestF32, 7.5, 0.001))
    host.advanceAnimations(0.5)
    Swag.require(Math.isEqualEpsilon(AnimationTestF32, 2.5, 0.001))

    host.advanceAnimations(0.25)
    Swag.require(AnimationTestF32 == 0 and not host.app.animator.isActive(handle))
}

// An endless track never completes on its own, and finishes on its resting value.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    host.setReducedMotion(false)

    let target  = Wnd.create!{Wnd}(ref host.root)
    var options = linearSecond()
    options.repeatCount = 0
    let forward = host.app.animator.animateF32(target, AnimationChannel.from("test.endless"), 0, 10, ref animationSetF32, options)

    host.advanceAnimations(6.5)
    Swag.require(AnimationTestF32 == 5 and host.app.animator.isActive(forward))
    host.finishAnimations()
    Swag.require(AnimationTestF32 == 10 and not host.app.animator.isActive(forward))

    // A ping-pong loop rests at the value it keeps returning to, which is where it began.
    options.autoReverse = true
    discard host.app.animator.animateF32(target, AnimationChannel.from("test.endless.pingpong"), 2, 8, ref animationSetF32, options)
    host.advanceAnimations(3.5)
    Swag.require(AnimationTestF32 == 5)
    host.finishAnimations()
    Swag.require(AnimationTestF32 == 2)
}

// Reduced motion collapses a decorative loop instead of leaving it running forever.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)

    let target  = Wnd.create!{Wnd}(ref host.root)
    var options = linearSecond()
    options.repeatCount = 0
    options.autoReverse = true
    discard host.app.animator.animateF32(target, AnimationChannel.from("test.reduced.loop"), 3, 9, ref animationSetF32, options)
    Swag.require(AnimationTestF32 == 3 and host.app.animator.activeCount() == 0)

    // An essential loop still reports, because reduced motion is about decoration.
    options.motion = .Essential
    let handle = host.app.animator.animateF32(target, AnimationChannel.from("test.reduced.essential"), 3, 9, ref animationSetF32, options)
    host.advanceAnimations(0.5)
    Swag.require(AnimationTestF32 == 6 and host.app.animator.isActive(handle))
    host.finishAnimations()
}

// Presentation scale moves the painted rectangle around its pivot and leaves layout alone.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    host.setReducedMotion(false)

    let target = Wnd.create!{Wnd}(ref host.root, {40, 20, 100, 50})
    Swag.require(target.presentationRect() == {40, 20, 100, 50})

    target.setPresentationScale({0.5, 0.5})
    Swag.require(target.presentationRect() == {65, 32.5, 50, 25})
    Swag.require(target.position == {40, 20, 100, 50})

    // A corner pivot keeps that corner still.
    target.setPresentationPivot({})
    Swag.require(target.presentationRect() == {40, 20, 50, 25})

    target.setPresentationOffset({10, -4})
    Swag.require(target.presentationRect() == {50, 16, 50, 25})

    target.resetPresentation()
    Swag.require(target.presentationRect() == {40, 20, 100, 50})
    Swag.require(target.presentationScale == Math.Point{1, 1} and target.presentationPivot == Math.Point{0.5, 0.5})

    // The same state, driven through the scheduler.
    discard host.app.animator.animateF32(target, AnimationChannel.from("test.scale"), 1, 2, func(wnd, value) { wnd.setPresentationScale(Math.Point{value, value}) }, linearSecond())
    host.advanceAnimations(0.5)
    Swag.require(target.presentationScale == Math.Point{1.5, 1.5})
    Swag.require(target.presentationRect() == {15, 7.5, 150, 75})
    host.finishAnimations()
    Swag.require(target.presentationScale == Math.Point{2, 2})
    discard host.render()
}

// Explicit endpoint borrows permit immediate callbacks to update the caller's values.
// Subsequent frames use the endpoints already stored in the track, not their old addresses.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    host.setReducedMotion(false)
    let target  = Wnd.create!{Wnd}(ref host.root)
    let options = linearSecond()

    var point    = Math.Point{1, 2}
    var pointEnd = Math.Point{3, 4}
    discard host.app.animator.animatePointBorrowed(target,
                                                   AnimationChannel.from("test.borrow.point"),
                                                   ref point,
                                                   ref pointEnd,
                                                   func|ref point, ref pointEnd|(_, value) { point = value
                                                       pointEnd = {} },
                                                   options)

    var vector    = Math.Vector4{1, 2, 3, 4}
    var vectorEnd = Math.Vector4{5, 6, 7, 8}
    discard host.app.animator.animateVector4Borrowed(target,
                                                     AnimationChannel.from("test.borrow.vector"),
                                                     ref vector,
                                                     ref vectorEnd,
                                                     func|ref vector, ref vectorEnd|(_, value) { vector = value
                                                         vectorEnd = {} },
                                                     options)

    var rect    = Math.Rectangle{1, 2, 3, 4}
    var rectEnd = Math.Rectangle{5, 6, 7, 8}
    discard host.app.animator.animateRectangleBorrowed(target,
                                                       AnimationChannel.from("test.borrow.rectangle"),
                                                       ref rect,
                                                       ref rectEnd,
                                                       func|ref rect, ref rectEnd|(_, value) { rect = value
                                                           rectEnd = {} },
                                                       options)

    var color    = Color.fromArgb(Argb.Black)
    var colorEnd = Color.fromArgb(Argb.White)
    discard host.app.animator.animateColorBorrowed(target,
                                                   AnimationChannel.from("test.borrow.color"),
                                                   ref color,
                                                   ref colorEnd,
                                                   func|ref color, ref colorEnd|(_, value) { color = value
                                                       colorEnd = {} },
                                                   options)

    Swag.require(pointEnd == {} and vectorEnd == {} and rectEnd == {} and colorEnd == {})
    host.finishAnimations()
    Swag.require(point == Math.Point{3, 4})
    Swag.require(vector == Math.Vector4{5, 6, 7, 8})
    Swag.require(rect == {5, 6, 7, 8})
    Swag.require(color == Color.fromArgb(Argb.White))
}

// The completion of a group that cancels other animations leaves the pass that reached it on solid ground.
#test
{
    var host: Testing.HeadlessHost
    host.setup(100, 100)
    let animator = ref host.app.animator
    let channel  = AnimationChannel.from("test.nested")

    AnimationTestCompleted = 0
    var targets: Array!{*Wnd}
    for index in 3
    {
        let target = Wnd.create!{Wnd}(ref host.root, null, {0, 0, 10, 10})
        targets.add(target)

        let second = index == 1
        var group  = AnimationGroup.concurrent()
        group.addF32(target, channel, 0, 1, func(_, _) {}, {duration: second ? 10_ms : 1000_ms, motion: .Essential})
        if second
        {
            // It ends in the first pass, and takes the one before it and the one after it along.
            group.completion = func|animator, ref targets|(_)
            {
                animator.cancelTarget(targets[0])
                animator.cancelTarget(targets[2])
            }
        }
        else
        {
            group.completion = ref animationCompleted
        }

        discard animator.start(#move group)
    }

    animator.advance(0.02)
    Swag.require(animator.activeCount() == 0)
    Swag.require(AnimationTestCompleted == 2 and AnimationTestResult == .Cancelled)
}
