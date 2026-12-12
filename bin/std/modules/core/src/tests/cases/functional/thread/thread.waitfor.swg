#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

struct ThreadWaitProbe
{
    event: Sync.Event
}

func blockThreadUntilSignaled(thread: *const Threading.Thread)
{
    let probe = cast(*ThreadWaitProbe, unwrap thread.userParam)
    probe.event.wait()
}

func emptyThread(_: *const Threading.Thread) {}

#test
{
    var probe: ThreadWaitProbe
    probe.event.init(manual: true)

    var thread: Threading.Thread
    expect thread.init(ref blockThreadUntilSignaled, ref probe)
    expect thread.start()

    Swag.require(not (expect thread.waitFor(Time.Duration.fromMilliseconds(0))))
    Swag.require(thread.isValid())

    probe.event.signal()
    Swag.require(expect thread.waitFor(Time.Duration.fromSeconds(1)))
    Swag.require(not thread.isValid())

    expect thread.init(ref emptyThread)
    expect thread.start()
    Swag.require(expect thread.waitFor(Time.Duration.fromSeconds(1)))
}

#test
{
    var thread: Threading.Thread
    expect thread.init(ref emptyThread)

    Swag.require(not (expect thread.waitFor(Time.Duration.fromMilliseconds(0))))
    expect thread.start()

    var secondStartFailure: Swag.Error
    discard catch thread.start() into secondStartFailure
    Swag.require(secondStartFailure.value() is Errors.BadParameterError)
    Swag.require(Errors.message(secondStartFailure.value()) == "thread already started")

    Swag.require(expect thread.waitFor(Time.Duration.fromSeconds(1)))
    Swag.require(not thread.isValid())
}

#test
{
    var thread: Threading.Thread
    expect thread.init(ref emptyThread)
    expect thread.start()

    var elapsed: Time.Stopwatch
    elapsed.start()
    while not (expect thread.waitFor(0_ms))
    {
        Swag.require(elapsed.elapsedMilliseconds() < 5_000)
        Threading.Thread.yield()
    }

    Swag.require(not thread.isValid())
}
