#global #[Swag.StrictSafety]
#global private

using Swag

// The callback runs on an operating-system worker thread. That thread never entered Swag, so the
// runtime would hand it a default context created on first access; the timer inherits the
// arming thread's policy and user values. The marker below travels through that snapshot.

const TimerTestMarker = 0x5741474E_u64

var g_timerFired:  Swag.AtomicValue!{u32}
var g_timerMarker: Swag.AtomicValue!{u64}

func timerTestCallback(_: *Time.Timer)
{
    g_timerMarker.store(Swag.getContext().user0)
    g_timerFired.add(1)
}

#test
{
    requireError(try Time.Timer.create(0_ms, ref timerTestCallback), Errors.BadParameterError, "timer delay must be positive and finite")

    var infiniteDelay = Time.Duration.fromSeconds(1)
    #[Swag.Trusted("A duration is one f64 of seconds")]
    {
        deref cast(*f64, ref infiniteDelay) = Swag.F64.Inf
    }

    requireError(try Time.Timer.create(infiniteDelay, ref timerTestCallback), Errors.BadParameterError, "timer delay must be positive and finite")

    let tooLong = Time.Duration.fromSeconds(cast(f64, Swag.U32.Max) / 1000.0)
    requireError(try Time.Timer.create(tooLong, ref timerTestCallback), Errors.OverflowError, "timer delay must be between 1 and 4294967294 milliseconds")
}

#test
{
    let context       = Swag.getContext()
    let previousUser0 = context.user0
    context.user0 = TimerTestMarker
    defer context.user0 = previousUser0

    var timer = expect Time.Timer.create(1_ms, ref timerTestCallback)

    // The worker thread is scheduled by the operating system.
    Threading.waitUntil("the timer fires", func||()->bool => g_timerFired.load() != 0)
    Swag.require(g_timerMarker.load() == TimerTestMarker)

    timer.release()
}

var g_timerOwnedFired: Swag.AtomicValue!{u32}
var g_timerOwnedBad:   Swag.AtomicValue!{u32}

func failTimerMessage(text: string) fail
{
    fail Errors.BadParameterError{Errors.mkString(text)}
}

func timerOwnedContextCallback(_: *Time.Timer)
{
    let context = Swag.getContext()
    if context.errorIndex != 0 or
       context.hasError != 0 or
       context.curError != null or
       context.errorCaptures != null or
       context.tempAllocator.block != null or
       context.tempAllocator.firstLeak != null or
       context.errorAllocator.block != null or
       context.errorAllocator.firstLeak != null
    {
        g_timerOwnedBad.add(1)
    }

    var errorOutcome: Swag.Error
    catch failTimerMessage("the callback owns this copied error message") into errorOutcome
    let error = errorOutcome.value()
    if Errors.message(error) != "the callback owns this copied error message"
    {
        g_timerOwnedBad.add(1)
    }

    Threading.Thread.sleep(3_ms)
    g_timerOwnedFired.add(1)
}

// Arming while a captured error is live must not lend its owner, message blocks or mutable
// error stack to an OS callback. Repeated callbacks each start with fresh storage.
#test
{
    if Swag.jit()
    {
        return
    }

    g_timerOwnedFired.store(0)
    g_timerOwnedBad.store(0)
    var creatorErrorOutcome: Swag.Error
    catch failTimerMessage("the creator retains its own copied error message") into creatorErrorOutcome
    let creatorError = creatorErrorOutcome.value()
    var timer        = expect Time.Timer.create(1_ms, ref timerOwnedContextCallback, periodic: true)
    Threading.waitUntil("the periodic timer fires four times", func||()->bool => g_timerOwnedFired.load() >= 4)
    timer.release()

    Swag.require(g_timerOwnedFired.load() >= 4)
    Swag.require(g_timerOwnedBad.load() == 0)
    Swag.require(Errors.message(creatorError) == "the creator retains its own copied error message")
}

var g_TimerHasDefault: Swag.AtomicFlag
var g_TimerDone:       Swag.AtomicFlag

func timerAllocatorCallback(_: *Time.Timer)
{
    let context = Swag.getContext()
    if context.allocator == context.defaultAllocator
    {
        discard g_TimerHasDefault.raise()
    }

    discard g_TimerDone.raise()
}

// A timer can last longer than the block that creates it, so that its callbacks do not take the allocator of this block.
#test
{
    g_TimerHasDefault.reset()
    g_TimerDone.reset()
    #[Swag.Trusted("The temporary allocator belongs to the thread, and the timer is released inside the block")]
    {
        Memory.withTemporaryAllocator()
        {
            var timer = expect Time.Timer.create(1_ms, ref timerAllocatorCallback)
            Threading.waitUntil("the timer fires", func||()->bool => g_TimerDone.isRaised())
            timer.release()
        }
    }

    Swag.require(g_TimerHasDefault.isRaised())
}
