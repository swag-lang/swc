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

    // These deadlines only report a hang: the end of the thread is what ends each wait.
    probe.event.signal()
    Swag.require(expect thread.waitFor(Time.Duration.fromSeconds(600)))
    Swag.require(not thread.isValid())

    expect thread.init(ref emptyThread)
    expect thread.start()
    Swag.require(expect thread.waitFor(Time.Duration.fromSeconds(600)))
}

#test
{
    var thread: Threading.Thread
    expect thread.init(ref emptyThread)

    Swag.require(not (expect thread.waitFor(Time.Duration.fromMilliseconds(0))))
    expect thread.start()

    requireError(try thread.start(), Errors.BadParameterError, "thread already started")

    Swag.require(expect thread.waitFor(Time.Duration.fromSeconds(600)))
    Swag.require(not thread.isValid())
}

#test
{
    var thread: Threading.Thread
    expect thread.init(ref emptyThread)
    expect thread.start()

    Threading.waitUntil("a zero wait sees the thread ended", func|ref thread|()->bool => expect thread.waitFor(0_ms))

    Swag.require(not thread.isValid())
}
