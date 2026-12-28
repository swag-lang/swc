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
            outside.wait()
            return true
        })
    })
    expect observer.start()
    defer
    {
        leave.signal()
        observer.wait()
    }

    entered.wait()
    let loaders  = ref loader
    let input    = ref source
    var pending: Streaming.Request
    let accepted = expect loader.tryBatch(func|loaders, input, ref pending|() fail
    {
        pending = loaders.request({source: input, resource: "pending", size: 4, decode: func(_: *Streaming.DecodeContext) {}})
    })
    defer loader.release(pending)

    var sample: Streaming.LoaderStats
    Threading.waitUntil("the pending decode takes its slot", func|loader = ref loader, ref sample|()->bool
    {
        discard loader.needsService(ref sample)
        return sample.decoding == 1
    })

    loader.release(pending)

    leave.signal()
    Swag.require(accepted and sample.stagingBytes == 4)

    let following = loader.request({decode: func(context: *Streaming.DecodeContext) { context.output.add("next") }})
    defer loader.release(following)
    loader.waitFor(following)
    Swag.require(loader.state(pending) == .Released and loader.stats().cancelled == 1)
    Swag.require(cast(string, loader.data(following)) == "next")
    loader.release(following)
    Swag.require(loader.stats().decoding == 0 and loader.stats().stagingBytes == 0)
}

// A cook can release its charge before another decoder has finished parking. The retry
// must wait for the previous worker to leave its slot, then resume outside a frame pump.
#test
{
    if Swag.jit()
    {
        return
    }

    const Budget = 4096_u64
    var held = Cook.reserveProcessCookMemory(Budget, Budget)
    Swag.require(held.hasValue())
    var loader = Streaming.Loader.create({submitOnWorker: true}, "Decode memory handoff", decodeWorkers: 1)
    var denied = Sync.Event.create()
    var leave  = Sync.Event.create()
    var attempts: u32
    let request = loader.request({decode: func|ref denied, ref leave, ref attempts|(context: *Streaming.DecodeContext)
    {
        discard Swag.atomicAdd(ref attempts, 1)
        let revision = Cook.processCookMemoryVersion()
        let charge   = Cook.reserveProcessCookMemory(Budget, Budget)
        if not charge.hasValue()
        {
            context.retryAfterCookMemory(revision)
            denied.signal()
            leave.wait()
            return
        }

        context.output.add("ready")
    }})
    defer loader.release(request)
    defer leave.signal()
    Swag.require(expect denied.waitFor(30_s))
    held = {}
    leave.signal()
    loader.waitFor(request)
    Swag.require(loader.state(request) == .Ready and cast(string, loader.data(request)) == "ready")
    Swag.require(Swag.atomicLoad(ref attempts) == 2)
}

// An inactive streamer releases cached blocks immediately and returns a borrowed
// block only after the cancelled decoder has stopped using it.
#test
{
    if Swag.jit()
    {
        return
    }

    var source: Streaming.MemorySource
    source.add("cached", "cached")
    var bytes: [8192] u8
    bytes[0] = 33
    source.add("live", bytes)
    var loader = Streaming.Loader.create({submitOnWorker: true}, "Inactive staging", decodeWorkers: 1)
    let cached = loader.request({source: ref source, resource: "cached", size: 6})
    loader.waitFor(cached)
    loader.release(cached)
    Swag.require(loader.stats().stagingCapacity == 4096)

    var entered = Sync.Event.create()
    var leave   = Sync.Event.create()
    let live = loader.request({source: ref source, resource: "live", size: 8192,
                                decode: func|ref entered, ref leave|(context: *Streaming.DecodeContext)
    {
        entered.signal()
        leave.wait()
        Swag.require(context.input[0] == 33)
    }})
    defer leave.signal()
    Swag.require(expect entered.waitFor(30_s))
    Swag.require(loader.stats().stagingCapacity == 12288)

    loader.setStagingReuse(false)
    Swag.require(loader.stats().stagingCapacity == 8192)
    loader.release(live)
    leave.signal()
    Threading.waitUntil("the inactive loader returns the last staging block", func|loader = ref loader|()->bool
    {
        let stats = loader.stats()
        return stats.decoding == 0 and stats.stagingCapacity == 0
    })
    Swag.require(loader.state(live) == .Released)

    loader.setStagingReuse(true)
    let resumed = loader.request({source: ref source, resource: "cached", size: 6})
    loader.waitFor(resumed)
    loader.release(resumed)
    Swag.require(loader.stats().stagingCapacity == 4096)
}
