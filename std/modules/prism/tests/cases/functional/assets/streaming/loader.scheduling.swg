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

// A batch refused by a busy loader is tried again for as long as its owner asks for it.
#test
{
    if Swag.jit()
    {
        return
    }

    var loader  = Streaming.Loader.create({submitOnWorker: true})
    var entered = Sync.Event.create()
    var leave   = Sync.Event.create()
    let held    = ref loader
    let inside  = ref entered
    let outside = ref leave
    var holder: Threading.Thread
    expect holder.init(func|held, inside, outside|(_: *const Threading.Thread)
    {
        held.mutex.lock()
        defer held.mutex.unlock()
        inside.signal()
        outside.wait()
    })
    expect holder.start()
    defer
    {
        leave.signal()
        holder.wait()
    }

    entered.wait()
    var runs, refusals: u32
    let once = expect loader.tryBatch(func|ref runs|() fail { runs += 1 })
    Swag.require(not once and runs == 0)

    let stopped = expect loader.tryBatch(func|ref runs|() fail { runs += 1 }, retry: func|ref refusals|()->bool
    {
        refusals += 1
        return refusals < 3
    })
    Swag.require(not stopped and runs == 0 and refusals == 3)

    let admitted = expect loader.tryBatch(func|ref runs|() fail { runs += 1 }, retry: func|outside|()->bool
    {
        outside.signal()
        return true
    })
    Swag.require(admitted and runs == 1)
}

// Cancelling a serial load keeps its admission until the decoder has left. An ordinary
// decode can run in the meantime, and a failed serial read releases the turn for its successor.
#test
{
    if Swag.jit()
    {
        return
    }

    var source: Streaming.MemorySource
    source.add("held", "held")
    source.add("next", "next")
    source.add("ordinary", "quick")
    var loader = Streaming.Loader.create({submitOnWorker: true, maxDecodesInFlight: 2}, "Serial reads", decodeWorkers: 2)
    var entered = Sync.Event.create()
    var leave = Sync.Event.create()
    let held = loader.request({source: ref source, resource: "held", size: 4, serialRead: true,
                               decode: func|ref entered, ref leave|(_: *Streaming.DecodeContext)
                               {
                                   entered.signal()
                                   leave.wait()
                               }})
    defer leave.signal()
    Swag.require(expect entered.waitFor(30_s))

    let missing = loader.request({source: ref source, resource: "missing", size: 4, priority: 2, serialRead: true})
    defer loader.release(missing)
    let next = loader.request({source: ref source, resource: "next", size: 4, serialRead: true})
    defer loader.release(next)
    loader.release(held)

    let ordinary = loader.request({source: ref source, resource: "ordinary", size: 5,
                                    decode: func(context: *Streaming.DecodeContext) { context.output.add(context.input) }})
    defer loader.release(ordinary)
    loader.waitFor(ordinary)
    Swag.require(cast(string, loader.data(ordinary)) == "quick")
    Swag.require(loader.state(missing) == .Queued and loader.state(next) == .Queued)
    Swag.require(loader.stats().decoding == 1 and loader.stats().bytesRead == 9)

    leave.signal()
    loader.waitFor(missing)
    loader.waitFor(next)
    Swag.require(loader.state(missing) == .Failed and loader.state(next) == .Ready)
    Swag.require(cast(string, loader.data(next)) == "next" and loader.stats().cancelled == 1)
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

// A range decoded for a cook leaves it its whole workspace. Once the cook has ended, its delivery
// keeps its own bytes only, and no longer counts as a cook that will give memory back.
#test
{
    if Swag.jit()
    {
        return
    }

    const Budget = 4096_u64
    var source: Streaming.MemorySource
    source.add("range", "range")
    var loader = Streaming.Loader.create({submitOnWorker: true}, "Cook charge", decodeWorkers: 1)
    var charge = Cook.reserveProcessCookMemory(Budget, Budget)
    Swag.require(charge.hasValue())
    let range = loader.request({source: ref source, resource: "range", size: 5, cookMemory: charge, cookInput: true,
                                decode: func(context: *Streaming.DecodeContext) { context.output.add(context.input) }})
    defer loader.release(range)
    loader.waitFor(range)
    Swag.require(loader.state(range) == .Ready and Cook.holdsProcessCookMemory())
    Swag.require(Cook.availableCookMemory(Budget) == 0)

    let cook = loader.request({after: [range], cookMemory: charge,
                               decode: func(context: *Streaming.DecodeContext) { context.output.add(context.dependency(0)) }})
    defer loader.release(cook)
    charge = {}
    loader.waitFor(cook)
    Swag.require(cast(string, loader.data(cook)) == "range" and not Cook.holdsProcessCookMemory())
    let room = Cook.availableCookMemory(Budget)
    Swag.require(room > 0 and room < Budget)

    loader.release(range)
    loader.release(cook)
    Swag.require(Cook.availableCookMemory(Budget) == Budget)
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

// Both loaders share one staging ceiling, and a release wakes the independently
// dispatched loader without relying on a frame pump.
#test
{
    if Swag.jit()
    {
        return
    }

    var source: Streaming.MemorySource
    var payload: [12288] u8
    payload[0] = 62
    source.add("payload", payload)
    var budget = Streaming.StagingBudget{limit: 8192}
    var first  = Streaming.Loader.create({submitOnWorker: true, stagingBudget: 16384})
    var second = Streaming.Loader.create({submitOnWorker: true, stagingBudget: 16384})
    first.shareStagingBudget(ref budget)
    second.shareStagingBudget(ref budget)

    for size in [8192_u64, 12288]
    {
        Swag.require(first.canStageSource(size))
        let held = first.request({source: ref source, resource: "payload", size: size})
        first.waitFor(held)
        Swag.require(first.stats().stagingBytes == size)
        Swag.require(not second.canStageSource(4096))
        let other = second.request({source: ref source, resource: "payload", size: 4096})
        Swag.require(second.state(other) == .Queued and second.stats().stagingBytes == 0)
        first.release(held)

        Threading.waitUntil("the released shared reservation wakes the other loader", func|second = ref second, other|()->bool
        {
            return second.state(other) == .Ready
        })
        Swag.require(second.data(other)[0] == 62 and second.stats().stagingBytes == 4096)
        Swag.require(first.canStageSource(4096) and not first.canStageSource(4097))
        Swag.require(first.stats().stagingCapacity == 0)
        second.release(other)
        Swag.require(first.stats().stagingBytes == 0 and second.stats().stagingBytes == 0)
    }

    let blocked = first.request({source: ref source, resource: "payload", size: 8192})
    first.waitFor(blocked)
    let alternate = second.request({source: ref source, resource: "payload", size: 4096})
    Swag.require(second.state(alternate) == .Queued and first.holdsStalledReadStaging(blocked))
    first.grantPeerStagingProgress()
    second.waitFor(alternate)
    Swag.require(first.stats().stagingBytes == 8192 and second.stats().stagingBytes == 4096)
    let queued = first.request({source: ref source, resource: "payload", size: 4096})
    second.grantPeerStagingProgress()
    Swag.require(first.state(queued) == .Queued)
    second.release(alternate)
    first.release(blocked)
    first.waitFor(queued)
    Swag.require(first.state(queued) == .Ready)
    first.release(queued)

    var pending: Streaming.Request
    scope
    {
        var closing = Streaming.Loader.create({submitOnWorker: true})
        closing.shareStagingBudget(ref budget)
        let retained = closing.request({source: ref source, resource: "payload", size: 8192})
        closing.waitFor(retained)
        pending = second.request({source: ref source, resource: "payload", size: 4096})
        Swag.require(second.state(pending) == .Queued)
    }

    Threading.waitUntil("destroying a loader refunds its staging reservation", func|second = ref second, pending|()->bool
    {
        return second.state(pending) == .Ready
    })
    second.release(pending)

    // Independent dependency chains can each make progress even with their parents held.
    let firstSource = first.request({source: ref source, resource: "payload", size: 4096})
    let secondSource = second.request({source: ref source, resource: "payload", size: 4096})
    first.waitFor(firstSource)
    second.waitFor(secondSource)
    let firstChild  = first.request({source: ref source, resource: "payload", size: 4096, after: [firstSource]})
    first.waitFor(firstChild)
    let secondChild = second.request({source: ref source, resource: "payload", size: 4096, after: [secondSource]})
    Swag.require(second.state(secondChild) == .Queued)
    first.release(firstChild)
    first.release(firstSource)
    second.waitFor(secondChild)
    Swag.require(second.state(secondChild) == .Ready)
    second.release(secondChild)
    second.release(secondSource)
    Swag.require(first.stats().stagingBytes == 0 and second.stats().stagingBytes == 0)
}

// Two requests whose sizes fit can still need more arena pages than the shared budget.
#test
{
    if Swag.jit()
    {
        return
    }

    var source: Streaming.MemorySource
    var payload: [4097] u8
    payload[0] = 62
    payload[4096] = 97
    source.add("unaligned", payload)
    var budget = Streaming.StagingBudget{limit: 12288}
    var first  = Streaming.Loader.create({submitOnWorker: true})
    var second = Streaming.Loader.create({submitOnWorker: true})
    first.shareStagingBudget(ref budget)
    second.shareStagingBudget(ref budget)

    first.setStagingReuse(false)
    second.setStagingReuse(false)

    for _ in 3
    {
        let held = first.request({source: ref source, resource: "unaligned", size: payload.count})
        first.waitFor(held)
        let pending = second.request({source: ref source, resource: "unaligned", size: payload.count})
        let capacity = first.stats().stagingCapacity + second.stats().stagingCapacity
        Swag.require(second.state(pending) == .Queued and capacity == 8192)
        Swag.require(first.stats().stagingBytes == capacity and second.stats().stagingBytes == 0)
        first.release(held)

        second.waitFor(pending)
        Swag.require(second.data(pending) == payload and second.stats().stagingCapacity == 8192)
        second.release(pending)
        Swag.require(first.stats().stagingBytes == 0 and second.stats().stagingBytes == 0)
    }
}
