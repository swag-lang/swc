#global #[Swag.StrictSafety]
#global private

using Swag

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
