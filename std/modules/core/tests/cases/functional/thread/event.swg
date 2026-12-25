#global private

using Swag

#static if #os == Swag.TargetOs.Windows
{
    const InvalidEventError = 6
}
else
{
    const InvalidEventError = 22
}

var eventStatusPanicCount:     u32
var eventStatusBorrowLive:     bool
var eventStatusObservedBorrow: bool

func observeEventStatusPanic(_: maybe string, _: SourceCodeLocation)
{
    eventStatusPanicCount     += 1
    eventStatusObservedBorrow = eventStatusObservedBorrow or eventStatusBorrowLive
}

func signalEventAfterDelay(thread: *const Threading.Thread)
{
    Threading.Thread.sleep(Time.Duration.fromMilliseconds(5))
    let event = cast(*Sync.Event, unwrap thread.userParam)
    event.signal()
}

// Waiting on an event without native state fails instead of reporting a timeout.
#test
{
    var event: Sync.Event
    requireError(try event.waitFor(Time.Duration.fromMilliseconds(0)), SystemError)
}

// Timeout validation runs before native-state access and rejects durations beyond the wait range.
#test
{
    var event: Sync.Event
    requireError(try event.waitFor(Time.Duration.fromSeconds(Swag.F64.Max)), Errors.BadParameterError)
}

// A pre-signaled auto-reset event can be consumed once, and release is safe to repeat.
#test
{
    var event: Sync.Event
    event.init(manual: false, initState: true)
    Swag.require(event.isValid())
    Swag.require(expect event.waitFor(Time.Duration.fromMilliseconds(0)))
    Swag.require(not (expect event.waitFor(Time.Duration.fromMilliseconds(0))))

    event.release()
    event.release()
    Swag.require(not event.isValid())
}

// Repeated signals coalesce while an auto-reset event is already signaled.
#test
{
    var event: Sync.Event
    event.init(manual: false)
    event.signal()
    event.signal()

    Swag.require(expect event.waitFor(Time.Duration.fromMilliseconds(0)))
    Swag.require(not (expect event.waitFor(Time.Duration.fromMilliseconds(0))))
}

// A timed event wait distinguishes an expiration, an already-pending signal and a later signal.
#test
{
    var event: Sync.Event
    event.init(manual: true)
    Swag.require(not (expect event.waitFor(Time.Duration.fromMilliseconds(1))))

    event.signal()
    Swag.require(expect event.waitFor(Time.Duration.fromMilliseconds(0)))
    Swag.require(expect event.waitFor(Time.Duration.fromMilliseconds(0)))
    event.reset()
    Swag.require(not (expect event.waitFor(Time.Duration.fromMilliseconds(0))))
}

// Timed waits wake when another thread signals before the deadline.
#test
{
    var event: Sync.Event
    event.init(manual: false)
    var worker: Threading.Thread
    discard expect worker.init(ref signalEventAfterDelay, ref event)
    discard expect worker.start()
    defer if worker.isValid()
    {
        worker.wait()
    }

    // The deadline only reports a hang: the signal is what ends the wait.
    let signaled = expect event.waitFor(Time.Duration.fromSeconds(600))
    worker.wait()
    Swag.require(signaled)
    Swag.require(not (expect event.waitFor(Time.Duration.fromMilliseconds(0))))
}

// Status operations retain the ordinary event's manual-reset and synchronous wait behavior.
#test
{
    var event: Sync.Event
    event.init(manual: true)
    let signaled = event.signalStatus()
    let waited   = event.waitStatus()
    let reset    = event.resetStatus()
    Swag.require(signaled.isSuccess() and waited.isSuccess() and reset.isSuccess())
    expect signaled.raise()
    expect reset.raise()
    expect event.signalStatus().raise()
    expect event.waitStatus().raise()
}

// A genuine invalid-handle failure stays inert until the caller explicitly reports it.
// Error code zero still represents failure; catching a status releases its error storage.
#[Swag.Safety(.Expect, true)]
#test
{
    var allocator: Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    defer allocator.release()
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context: Context
    let allocatorInterface = Swag.makeInterface(ref allocator, #typeof(allocator), IAllocator)
    context.allocator        = allocatorInterface
    context.defaultAllocator = allocatorInterface
    context.errorAllocator.setCapacity(32, allocatorInterface)
    context.runtimeFlags = previous.runtimeFlags
    context.panic        = ref observeEventStatusPanic
    Swag.setContext(context)
    defer context.releaseErrorStorage()

    eventStatusPanicCount     = 0
    eventStatusBorrowLive     = true
    eventStatusObservedBorrow = false
    let baseline          = allocator.stats().countAlloc
    var event: Sync.Event
    let signal            = event.signalStatus()
    let reset             = event.resetStatus()
    let wait              = event.waitStatus()
    let beforeReport      = allocator.stats().countAlloc
    let hooksBeforeReport = eventStatusPanicCount
    eventStatusBorrowLive = false

    var validCodes = true
    scope
    {
        var errorOutcome: Swag.Error
        catch signal.raise() into errorOutcome
        let error = errorOutcome.value()
        if error is SystemError as value
        {
            validCodes = validCodes and value.errorID == InvalidEventError
        }
        else
        {
            validCodes = false
        }
    }

    let afterSignalCatch = allocator.stats().countAlloc

    scope
    {
        var errorOutcome: Swag.Error
        catch reset.raise() into errorOutcome
        let error = errorOutcome.value()
        if error is SystemError as value
        {
            validCodes = validCodes and value.errorID == InvalidEventError
        }
        else
        {
            validCodes = false
        }
    }

    let afterResetCatch = allocator.stats().countAlloc

    scope
    {
        var errorOutcome: Swag.Error
        catch wait.raise() into errorOutcome
        let error = errorOutcome.value()
        if error is SystemError as value
        {
            validCodes = validCodes and value.errorID == InvalidEventError
        }
        else
        {
            validCodes = false
        }
    }

    let afterWaitCatch = allocator.stats().countAlloc

    scope
    {
        let noDetail = Sync.EventStatus{succeeded: false, errorCode: 0}
        var errorOutcome: Swag.Error
        catch noDetail.raise() into errorOutcome
        let error = errorOutcome.value()
        if error is SystemError as value
        {
            validCodes = validCodes and value.errorID == 0 and value.message != null
        }
        else
        {
            validCodes = false
        }
    }

    let afterNoDetailCatch = allocator.stats().countAlloc

    context.panic = previous.panic

    Swag.require(not signal.isSuccess() and not reset.isSuccess() and not wait.isSuccess())
    Swag.require(beforeReport == baseline and hooksBeforeReport == 0)
    Swag.require(validCodes, "event status must preserve the native failure codes")
    Swag.require(afterSignalCatch == baseline and
                 afterResetCatch == baseline and
                 afterWaitCatch == baseline and
                 afterNoDetailCatch == baseline,
                 "caught event failures must release their storage")
    Swag.require(eventStatusPanicCount == 0 and not eventStatusObservedBorrow)
}

#static if #os == Swag.TargetOs.Linux
{
    func waitForever(thread: *const Threading.Thread)
    {
        let event = cast(*Sync.Event, unwrap thread.userParam)
        event.wait()
    }

    // Releasing an event that a thread waits for panics instead of blocking, until a signal has released that thread.
    #test
    {
        for manual in [false, true]
        {
            var event: Sync.Event
            event.init(manual: manual)
            var worker: Threading.Thread
            expect worker.init(ref waitForever, ref event)
            expect worker.start()
            while not event.isAwaited()
            {
                Threading.Thread.yield()
            }

            let caught = Swag.catchPanic(func|ref event|() { event.release() })
            Swag.require(caught.raised and event.isValid())
            event.signal()
            worker.wait()
            event.release()
            Swag.require(not event.isValid())
        }
    }
}
