#global private

using Core, Swag

// An automatic request with no read can complete on the submitting thread when the pool
// has no workers, including during compile-time execution.
#test
{
    var loader  = Streaming.Loader.create({})
    let request = loader.request({decode: func(context: *Streaming.DecodeContext) { context.output.add("ready") }})
    defer loader.release(request)
    loader.waitFor(request)
    Swag.require(loader.state(request) == .Ready and cast(string, loader.data(request)) == "ready")
}

// The scheduler can be inside a wait predicate as a loader submits a decode. Keep
// the scheduler occupied until the reserved slot can be inspected and cancelled.
#test
{
    if Swag.jit()
    {
        return
    }

    Swag.drainWork()
    discard Swag.workerCount()
    var source: Streaming.MemorySource
    source.add("pending", "data")
    var loader  = Streaming.Loader.create({submitOnWorker: true, maxDecodesInFlight: 1})
    var entered = Sync.Event.create()
    var leave   = Sync.Event.create()
    let inside  = ref entered
    let outside = ref leave
    var observer: Threading.Thread
    expect observer.init(func|inside, outside|(_: *const Threading.Thread)
    {
        var calls = 0_u32
        Swag.helpUntil(func|inside, outside, ref calls|()->bool
        {
            calls += 1
            if calls == 1
            {
                return false
            }

            // The second call is made with the scheduler mutex held.
            inside.signal()
            let released = expect outside.waitFor(Time.Duration.fromMilliseconds(8000))
            Swag.require(released)
            return true
        })
    })
    expect observer.start()
    defer
    {
        leave.signal()
        observer.wait()
    }

    let parked   = expect entered.waitFor(Time.Duration.fromMilliseconds(5000))
    let loaders  = ref loader
    let input    = ref source
    var pending: Streaming.Request
    let accepted = expect loader.tryBatch(func|loaders, input, ref pending|() fail
    {
        pending = loaders.request({source: input, resource: "pending", size: 4, decode: func(_: *Streaming.DecodeContext) {}})
    })
    defer loader.release(pending)

    var timer:  Time.Stopwatch
    var sample: Streaming.LoaderStats
    timer.start()
    while sample.decoding != 1 and timer.elapsedMilliseconds() < 2000
    {
        discard loader.needsService(ref sample)
        Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
    }

    let canCancel = sample.decoding == 1
    if canCancel
    {
        loader.release(pending)
    }

    leave.signal()
    Swag.require(parked and accepted and canCancel and sample.stagingBytes == 4)

    let following = loader.request({decode: func(context: *Streaming.DecodeContext) { context.output.add("next") }})
    defer loader.release(following)
    loader.waitFor(following)
    Swag.require(loader.state(pending) == .Released and loader.stats().cancelled == 1)
    Swag.require(cast(string, loader.data(following)) == "next")
    loader.release(following)
    Swag.require(loader.stats().decoding == 0 and loader.stats().stagingBytes == 0)
}
