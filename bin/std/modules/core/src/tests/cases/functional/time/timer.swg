#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// The callback runs on an operating-system worker thread. That thread never entered Swag, so the
// runtime would hand it a default context created on first access; the timer inherits the
// arming thread's policy and user values. The marker below travels through that snapshot.

const TimerTestMarker = 0x5741474E_u64

var g_timerFired:  s32
var g_timerMarker: u64

func timerTestCallback(_: *Time.Timer)
{
    g_timerMarker = Swag.getContext().user0
    Atomic.add(ref g_timerFired, 1)
}

#test
{
    var zeroFailure: Swag.Error
    discard catch Time.Timer.create(0_ms, ref timerTestCallback) into zeroFailure
    Swag.require(zeroFailure.value() is Errors.BadParameterError)
    Swag.require(Errors.message(zeroFailure.value()) == "timer delay must be positive and finite")

    var infiniteDelay = Time.Duration.fromSeconds(1)
    let seconds       = cast(*f64, ref infiniteDelay)
    deref seconds = Swag.F64.Inf
    var infiniteFailure: Swag.Error
    discard catch Time.Timer.create(infiniteDelay, ref timerTestCallback) into infiniteFailure
    Swag.require(infiniteFailure.value() is Errors.BadParameterError)
    Swag.require(Errors.message(infiniteFailure.value()) == "timer delay must be positive and finite")

    let tooLong = Time.Duration.fromSeconds(cast(f64, Swag.U32.Max) / 1000.0)
    var rangeFailure: Swag.Error
    discard catch Time.Timer.create(tooLong, ref timerTestCallback) into rangeFailure
    Swag.require(rangeFailure.value() is Errors.OverflowError)
    Swag.require(Errors.message(rangeFailure.value()) == "timer delay must be between 1 and 4294967294 milliseconds")
}

#test
{
    let context       = Swag.getContext()
    let previousUser0 = context.user0
    context.user0 = TimerTestMarker
    defer context.user0 = previousUser0

    var timer = expect Time.Timer.create(1_ms, ref timerTestCallback)

    // The worker thread is scheduled by the operating system: wait for it, but never forever.
    for 200
    {
        if Atomic.get(ref g_timerFired) != 0
        {
            break
        }

        Threading.Thread.sleep(10_ms)
    }

    Swag.require(Atomic.get(ref g_timerFired) != 0)
    Swag.require(g_timerMarker == TimerTestMarker)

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
    for 200
    {
        if g_timerOwnedFired.load() >= 4
        {
            break
        }

        Threading.Thread.sleep(10_ms)
    }

    timer.release()

    Swag.require(g_timerOwnedFired.load() >= 4)
    Swag.require(g_timerOwnedBad.load() == 0)
    Swag.require(Errors.message(creatorError) == "the creator retains its own copied error message")
}
