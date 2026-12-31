#global private

using Swag, Core

// Pumps `loader` and returns the handles it delivered.
func pumped(loader: *Streaming.Loader)->Array!{Streaming.Request}
{
    var result: Array!{Streaming.Request}
    loader.pump(ref result)
    return result
}

// Two recipes can have the same low word as each other and as a physical read key.
#test
{
    var source: Streaming.MemorySource
    source.add("a", "first")
    source.add("b", "other")
    var loader = Streaming.Loader.create({manual: true})
    var a: Core.Hash.Md5.Digest
    a[0] = 1
    var b = a
    b[15] = 1
    let raw   = loader.request({source: ref source, resource: "b", size: 5, key: 1})
    let first = loader.requestContent({source: ref source, resource: "a", size: 5}, a)
    let other = loader.requestContent({source: ref source, resource: "b", size: 5}, b)
    loader.waitFor(first)
    let joined = loader.joinContent(a, 2)
    Swag.require(joined.isValid() and joined != first)
    loader.release(first)
    loader.waitFor(raw)
    loader.waitFor(other)
    Swag.check(cast(string, loader.data(joined)) == "first")
    Swag.check(cast(string, loader.data(other)) == "other")
    Swag.check(loader.stats().bytesRead == 15 and loader.stats().coalesced == 1)
    loader.release(joined)
    Swag.check(not loader.joinContent(a, 1).isValid())
    loader.release(other)
    loader.release(raw)
}

// Cancelling a completed read before the next pump must allow service to sleep.
#test
{
    var source: Streaming.MemorySource
    source.add("header", "ready")
    var loader  = Streaming.Loader.create({})
    let request = loader.request({source: ref source, resource: "header", size: 5})
    loader.waitFor(request)
    let other = loader.retainReady(request)
    Swag.require(other.isValid())
    loader.release(other)
    Swag.require(loader.needsService())
    loader.release(request)
    Swag.require(not loader.needsService() and pumped(ref loader).isEmpty())
}

// Every bounded pump takes the most urgent live tickets, including newly completed work.
#test
{
    var source: Streaming.MemorySource
    source.add("header", "ready")
    var loader = Streaming.Loader.create({manual: true})
    let desc = Streaming.RequestDesc{source: ref source, resource: "header", size: 5, key: 1}
    let first  = loader.request(desc)
    let second = loader.request(desc)
    let raised = loader.request(desc)
    let lowered = loader.request(desc)
    let cancelled = loader.request(desc)
    loader.waitFor(first)
    loader.setPriority(lowered, 5)
    loader.setPriority(cancelled, 3)

    var delivered: Array!{Streaming.Request}
    loader.pumpReady(ref delivered, 1)
    Swag.require(delivered.count == 1 and delivered[0] == lowered)
    Swag.require(loader.needsService())

    loader.release(cancelled)
    let replacement = loader.request(desc)
    Swag.require(replacement.index == cancelled.index and replacement.generation != cancelled.generation)
    loader.setPriority(raised, 10)
    loader.setPriority(replacement, -1)
    let urgent = loader.request({source: ref source, resource: "header", size: 5, priority: 11})
    loader.waitFor(urgent)
    loader.pumpReady(ref delivered, 2)
    Swag.require(delivered.count == 3 and delivered[1] == urgent and delivered[2] == raised)

    loader.pump(ref delivered)
    Swag.require(delivered.count == 6 and delivered[3] == first and delivered[4] == second and delivered[5] == replacement)
    Swag.require(not loader.needsService())
}

// A caller waiting for a decode with the pool can never execute a decode
// submitted to the interactive loader's dedicated workers.
#test
{
    if Swag.jit()
    {
        return
    }

    var source: Streaming.MemorySource
    source.add("header", "ready")
    var loader  = Streaming.Loader.create({submitOnWorker: true}, "Test Loader", decodeWorkers: 2)
    var decoded: AtomicValue!{u64}
    let request = loader.request({source: ref source, resource: "header", size: 5, decode: func|ref decoded|(context: *Streaming.DecodeContext) fail
    {
        decoded.store(cast(u64, Core.Env.Process.currentThreadId()))
        context.output.add(context.input)
    }})
    loader.waitFor(request)
    Swag.require(cast(string, loader.data(request)) == "ready")
    Swag.require(decoded.load() != 0 and decoded.load() != Core.Env.Process.currentThreadId())
    loader.release(request)
}

// A caller-owned destination is also the ready view. Releasing the handle while reading
// gives its memory back only after I/O can no longer touch it.
#test
{
    var source: FakeSource
    source.add("texture", "mips")
    var destination: [4] u8
    var released:    AtomicFlag
    var loader = Streaming.Loader.create({manual: true})
    let done   = ref released
    let desc   = Streaming.RequestDesc{source: ref source, resource: "texture", size: destination.count}
    let first  = loader.requestInto(desc, destination, func|done|() { discard done.raise() })
    Swag.require(not loader.retainReady(first).isValid())
    discard pumped(ref loader)
    source.advance()
    discard pumped(ref loader)
    let lease = loader.retainReady(first)
    Swag.require(lease.isValid() and lease != first)
    loader.release(first)
    let view = loader.data(lease)
    Swag.require(view.buffer == cast([*] const u8, destination.buffer) and cast(string, view) == "mips")
    Swag.require(not released.isRaised() and pumped(ref loader).isEmpty())
    loader.release(lease)
    Swag.require(released.isRaised())
    released.reset()

    let cancelled = loader.requestInto(desc, destination, func|done|() { discard done.raise() })
    discard pumped(ref loader)
    loader.release(cancelled)
    Swag.require(not released.isRaised())
    source.advance()
    let delivered = pumped(ref loader)
    Swag.require(delivered.isEmpty() and released.isRaised())
}

// Nested batches keep every read queued until the outer callback returns, then dispatch by
// priority in one submission even though the least urgent request was added first.
#test
{
    var source: FakeSource
    source.add("fine", "f")
    source.add("coarse", "c")
    var loader  = Streaming.Loader.create({maxReadsInFlight: 2})
    var requests: [2] Streaming.Request
    let io      = ref source
    let loads   = ref loader
    let tickets = ref requests
    loader.batch(func|io, loads, tickets|()
    {
        (deref tickets)[0] = loads.request({source: io, resource: "fine", size: 1, priority: 1})
        loads.batch(func|io, loads, tickets|()
        {
            (deref tickets)[1] = loads.request({source: io, resource: "coarse", size: 1, priority: 2})
        })

        Swag.require(io.submitted.isEmpty())
    })

    Swag.require(loader.stats().batches == 1 and source.submitted.count == 2)
    Swag.require(source.submitted[0] == "coarse@0" and source.submitted[1] == "fine@0")
    source.advance()
    for request in requests
    {
        loader.release(request)
    }
}

// Submissions to a synchronous source may run arbitrary backend code before giving bytes back.
struct ObservedReadSource
{
    source:  Streaming.MemorySource
    thread:  AtomicValue!{u64}
    entered: maybe *Core.Sync.Event
    resume:  maybe *Core.Sync.Event
}

impl Streaming.ISource for ObservedReadSource
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Streaming.Read), completions: *Streaming.CompletionQueue)
    {
        .thread.store(Core.Env.Process.currentThreadId())
        if let resume = .resume
        {
            .entered?.signal()
            resume.wait()
        }

        let source: Streaming.ISource = ref .source
        source.submit(reads, completions)
    }
}

// A loader with a submission worker invokes the source off the calling thread even when the
// source completes each read inside submit. The caller-owned destination is kept until release.
#test
{
    var source: ObservedReadSource
    source.source.add("texture", "mips")
    var loader = Streaming.Loader.create({submitOnWorker: true})
    let caller = Core.Env.Process.currentThreadId()
    var destination: [4] u8
    var read:        Streaming.Request
    let io     = ref source
    let loads  = ref loader
    let bytes  = destination[until destination.count]
    loader.batch(func|io, loads, bytes, ref read|()
    {
        read = loads.requestInto({source: io, resource: "texture", size: bytes.count}, bytes, func||() {})
        Swag.require(io.thread.load() == 0)
    })

    loader.waitFor(read)
    Swag.require(loader.state(read) == .Ready and cast(string, loader.data(read)) == "mips")
    Swag.require(source.thread.load() != 0 and (Swag.jit() or source.thread.load() != caller))
    loader.release(read)
}

// Cancelling selected reads while the dispatcher is busy returns their reservations and never
// calls their source. A borrowed destination goes back to its caller exactly once.
#test
{
    if Swag.jit()
    {
        return
    }

    var entered = Core.Sync.Event.create()
    var resume  = Core.Sync.Event.create()
    var slow, skipped, useful: ObservedReadSource
    slow.source.add("first", "a")
    slow.entered = ref entered
    slow.resume  = ref resume
    skipped.source.add("data", "skip")
    useful.source.add("next", "yes")
    var releases:    AtomicValue!{u32}
    var destination: [4] u8 = [19, 19, 19, 19]
    var loader = Streaming.Loader.create({submitOnWorker: true, maxReadsInFlight: 3})
    defer resume.signal()
    let first = loader.request({source: ref slow, resource: "first", size: 1})
    entered.wait()

    let counter  = ref releases
    let desc     = Streaming.RequestDesc{source: ref skipped, resource: "data", size: 4}
    let borrowed = loader.requestInto(desc, destination, func|counter|() { discard counter.add(1) })
    let owned    = loader.request(desc)
    let next     = loader.request({source: ref useful, resource: "next", size: 3})
    Swag.require(loader.state(borrowed) == .Reading and loader.state(owned) == .Reading)
    Swag.require(loader.state(next) == .Queued)
    loader.release(borrowed)
    loader.release(owned)
    resume.signal()

    loader.waitFor(first)
    loader.waitFor(next)
    Swag.require(loader.state(first) == .Ready and loader.state(next) == .Ready)
    Swag.require(cast(string, loader.data(next)) == "yes")
    Swag.require(skipped.thread.load() == 0 and releases.load() == 1)
    Swag.require(destination == [19_u8, 19, 19, 19])
    loader.release(first)
    loader.release(next)
    let stats = loader.stats()
    Swag.require(stats.bytesRead == 4 and stats.batches == 2 and stats.cancelled == 2)
    Swag.require(stats.stagingBytes == 0 and stats.reading == 0 and loader.isIdle())
}

// A busy worker leaves the caller free to render. A later batch sends its reads on the worker.
#test
{
    if Swag.jit()
    {
        return
    }

    var source: ObservedReadSource
    source.source.add("data", "ready")
    var loader  = Streaming.Loader.create({submitOnWorker: true})
    var entered = Core.Sync.Event.create()
    var leave   = Core.Sync.Event.create()
    var worker: Swag.Work
    let loads   = ref loader
    let inside  = ref entered
    let outside = ref leave
    worker.submit(func|loads, inside, outside|()
    {
        let admitted = expect loads.tryBatch(func|inside, outside|() fail
        {
            inside.signal()
            outside.wait()
        })
        Swag.require(admitted)
    })
    defer
    {
        leave.signal()
        worker.wait()
    }

    entered.wait()
    let busy = expect loader.tryBatch(func||() fail { Swag.require(false) })
    Swag.require(not busy)
    var sample = Streaming.LoaderStats{completed: 17}
    Swag.require(loader.needsService(ref sample) and sample.completed == 17)
    leave.signal()
    worker.wait()
    Swag.require(not loader.needsService(ref sample) and sample.completed == 0)

    let io       = ref source
    var request: Streaming.Request
    let admitted = expect loader.tryBatch(func|loads, io, ref request|() fail
    {
        request = loads.request({source: io, resource: "data", size: 5})
        Swag.require(loads.state(request) == .Queued)
    })
    Swag.require(admitted)
    loader.waitFor(request)
    Swag.require(cast(string, loader.data(request)) == "ready")
    Swag.require(source.thread.load() != Core.Env.Process.currentThreadId())
    loader.release(request)
}

// Reads start most urgent first, one at a time under a limit of one read in flight.
#test
{
    var source: FakeSource
    source.add("a", "aaaa")
    source.add("b", "bbbb")
    source.add("c", "cccc")
    var loader = Streaming.Loader.create({manual: true, maxReadsInFlight: 1})
    let a      = loader.request({source: ref source, resource: "a", size: 4, priority: 1})
    let b      = loader.request({source: ref source, resource: "b", size: 4, priority: 3})
    let c      = loader.request({source: ref source, resource: "c", size: 4, priority: 2})
    for _ in 3
    {
        discard pumped(ref loader)
        source.advance()
    }

    discard pumped(ref loader)
    Swag.require(source.submitted.count == 3)
    Swag.require(source.submitted[0] == "b@0" and source.submitted[1] == "c@0" and source.submitted[2] == "a@0")
    Swag.require(cast(string, loader.data(a)) == "aaaa" and
                 cast(string, loader.data(b)) == "bbbb" and
                 cast(string, loader.data(c)) == "cccc")
    loader.release(a)
    loader.release(b)
    loader.release(c)
    Swag.require(loader.stats().stagingBytes == 0)
}

// A priority raised while queued moves the request ahead.
#test
{
    var source: FakeSource
    source.add("a", "a")
    source.add("b", "b")
    var loader = Streaming.Loader.create({manual: true, maxReadsInFlight: 1})
    let a      = loader.request({source: ref source, resource: "a", size: 1, priority: 1})
    let b      = loader.request({source: ref source, resource: "b", size: 1, priority: 2})
    loader.setPriority(a, 5)
    for _ in 2
    {
        discard pumped(ref loader)
        source.advance()
    }

    Swag.require(source.submitted[0] == "a@0" and source.submitted[1] == "b@0")
    let delivered = pumped(ref loader)
    Swag.require(delivered.count == 1 and delivered[0] == b)
    loader.release(a)
    loader.release(b)
}

// Delivery follows priority, and a ready request is delivered once.
#test
{
    var source: FakeSource
    source.add("a", "a")
    source.add("b", "b")
    var loader = Streaming.Loader.create({manual: true})
    let a      = loader.request({source: ref source, resource: "a", size: 1, priority: 1})
    let b      = loader.request({source: ref source, resource: "b", size: 1, priority: 2})
    discard pumped(ref loader)
    source.advance()
    let delivered = pumped(ref loader)
    Swag.require(delivered.count == 2 and delivered[0] == b and delivered[1] == a)
    Swag.require(pumped(ref loader).count == 0)
    Swag.require(loader.isIdle())
    loader.release(a)
    loader.release(b)
}

// A request released while queued is never read.
#test
{
    var source: FakeSource
    source.add("a", "aaaa")
    var loader = Streaming.Loader.create({manual: true})
    let a      = loader.request({source: ref source, resource: "a", size: 4})
    loader.release(a)
    discard pumped(ref loader)
    Swag.require(source.submitted.count == 0 and loader.state(a) == .Released)
    Swag.require(loader.stats().cancelled == 1 and loader.stats().stagingBytes == 0)
}

// A request released while it is read frees its buffer when the read completes, and is never
// delivered.
#test
{
    var source: FakeSource
    source.add("a", "aaaa")
    var loader = Streaming.Loader.create({manual: true})
    let a      = loader.request({source: ref source, resource: "a", size: 4})
    discard pumped(ref loader)
    Swag.require(loader.state(a) == .Reading and loader.stats().stagingBytes == 4)
    loader.release(a)
    Swag.require(loader.stats().stagingBytes == 4)
    source.flush()
    Swag.require(pumped(ref loader).count == 0)
    Swag.require(loader.stats().stagingBytes == 0 and loader.stats().cancelled == 1 and loader.isIdle())
}

// A request released while it decodes stops at the end of the decode, frees its output, and is
// never delivered.
#test
{
    var source: FakeSource
    source.add("a", "aaaa")
    var loader  = Streaming.Loader.create({manual: true})
    var handle: Streaming.Request
    var stopped = false
    let decode  = func|ref loader, ref handle, ref stopped|(context: *Streaming.DecodeContext)
    {
        loader.release(handle)
        stopped = context.isCancelled()
        context.output.resize(1000)
    }

    handle = loader.request({source: ref source, resource: "a", size: 4, decode: decode})
    discard pumped(ref loader)
    source.flush()
    Swag.require(pumped(ref loader).count == 0)
    Swag.require(stopped and loader.stats().stagingBytes == 0 and loader.stats().cancelled == 1)
}

// A ready request frees its data when released.
#test
{
    var source: FakeSource
    source.add("a", "aaaa")
    var loader = Streaming.Loader.create({manual: true})
    let a      = loader.request({source: ref source, resource: "a", size: 4, offset: 0})
    discard pumped(ref loader)
    source.flush()
    Swag.require(pumped(ref loader).count == 1 and loader.stats().stagingBytes == 4)
    loader.release(a)
    Swag.require(loader.stats().stagingBytes == 0 and loader.state(a) == .Released and loader.data(a).count == 0)
}

// Identical requests share one read; the load lives until both are released, and a request that
// joins a ready load is delivered at the next pump.
#test
{
    var source: FakeSource
    source.add("a", "abcdef")
    var loader = Streaming.Loader.create({manual: true})
    let first  = loader.request({source: ref source, resource: "a", offset: 2, size: 3, key: 42, priority: 1})
    let second = loader.request({source: ref source, resource: "a", offset: 2, size: 3, key: 42, priority: 1})
    Swag.require(first != second)
    discard pumped(ref loader)
    source.flush()
    Swag.require(pumped(ref loader).count == 2)
    Swag.require(source.submitted.count == 1 and loader.stats().coalesced == 1)
    loader.release(first)
    Swag.require(cast(string, loader.data(second)) == "cde")
    let third  = loader.request({source: ref source, resource: "a", offset: 2, size: 3, key: 42})
    let joined = pumped(ref loader)
    Swag.require(joined.count == 1 and joined[0] == third and source.submitted.count == 1)
    loader.release(second)
    loader.release(third)
    Swag.require(loader.stats().stagingBytes == 0)
}

// A request decodes after the requests it depends on, reading their data, even when its own read
// completes first.
#test
{
    var source: FakeSource
    source.add("header", "H")
    source.add("body", "B")
    var loader = Streaming.Loader.create({manual: true})
    source.delay("header", 3)
    let header = loader.request({source: ref source, resource: "header", size: 1, priority: 1})
    let joined = func(context: *Streaming.DecodeContext)
    {
        context.output.add(context.dependency(0))
        context.output.add(context.input)
    }

    var after: [1] Streaming.Request = [header]
    let body = loader.request({source: ref source, resource: "body", size: 1, after: after, decode: joined})
    loader.release(header)
    discard pumped(ref loader)
    source.advance()
    discard pumped(ref loader)
    Swag.require(loader.state(body) == .Waiting)
    source.flush()
    let delivered = pumped(ref loader)
    Swag.require(delivered.count == 1 and delivered[0] == body)
    Swag.require(cast(string, loader.data(body)) == "HB")
    loader.release(body)
    Swag.require(loader.stats().stagingBytes == 0 and loader.isIdle())
}

// A request of zero bytes reads nothing: it decodes once the requests it depends on are ready,
// composing their data, and one released before them never decodes. One that only depends on
// ready requests decodes at once.
#test
{
    var source: FakeSource
    source.add("first", "12")
    source.add("second", "34")
    var loader = Streaming.Loader.create({manual: true})
    let first  = loader.request({source: ref source, resource: "first", size: 2})
    let second = loader.request({source: ref source, resource: "second", size: 2})
    let joined = func(context: *Streaming.DecodeContext)
    {
        for index in context.dependencyCount()
        {
            context.output.add(context.dependency(index))
        }
    }

    var after: [2] Streaming.Request = [second, first]
    let composed  = loader.request({after: after, decode: joined})
    let cancelled = loader.request({after: after, decode: joined})
    Swag.require(loader.state(composed) == .Waiting)
    loader.release(cancelled)
    discard pumped(ref loader)
    source.flush()
    let delivered = pumped(ref loader)
    Swag.require(delivered.count == 3)
    Swag.require(cast(string, loader.data(composed)) == "3412")
    Swag.require(source.submitted.count == 2 and loader.stats().cancelled == 1)

    let again = loader.request({after: after, decode: joined})
    discard pumped(ref loader)
    Swag.require(cast(string, loader.data(again)) == "3412")
    loader.release(first)
    loader.release(second)
    loader.release(composed)
    loader.release(again)
    Swag.require(loader.stats().stagingBytes == 0 and loader.isIdle())
}

// Changing or removing the strongest consumer must update a shared read's scheduling priority.
#test
{
    for change in 3
    {
        var source: FakeSource
        source.add("shared", "S")
        source.add("other", "O")
        var loader = Streaming.Loader.create({manual: true, maxReadsInFlight: 1})
        let shared = loader.request({source: ref source, resource: "shared", size: 1})
        let other  = loader.request({source: ref source, resource: "other", size: 1, priority: 4})
        let decode  = func(context: *Streaming.DecodeContext)
        {
            for index in context.dependencyCount()
            {
                context.output.add(context.dependency(index))
            }
        }

        let branch = loader.request({after: [shared, shared], priority: 1, decode})
        let sibling = loader.request({after: [shared], priority: 2, decode})
        let cancelled = loader.request({after: [shared], priority: 12, decode})
        let leaf = loader.request({after: [branch], priority: 10, decode})
        loader.release(shared)
        loader.release(cancelled)
        if change == 1
        {
            loader.setPriority(leaf, 3)
        }
        else if change == 2
        {
            loader.release(leaf)
        }

        discard pumped(ref loader)
        Swag.require(source.submitted.count == 1)
        Swag.require(source.submitted[0] == (change == 0 ? "shared@0" : "other@0"))
        source.flush()
        discard pumped(ref loader)
        source.flush()
        discard pumped(ref loader)
        Swag.require(source.submitted.count == 2 and cast(string, loader.data(other)) == "O")
        Swag.require(cast(string, loader.data(branch)) == "SS" and cast(string, loader.data(sibling)) == "S")
        if change != 2
        {
            Swag.require(cast(string, loader.data(leaf)) == "SS")
            loader.release(leaf)
        }

        loader.release(branch)
        loader.release(sibling)
        loader.release(other)
        Swag.require(loader.isIdle() and loader.stats().stagingBytes == 0)
    }
}

// Holding a failed result leaves its error queryable while ready and queued dependencies are
// released. A sibling with another caller remains readable at its own priority.
#test
{
    var source: FakeSource
    source.add("ready", "ready")
    source.add("shared", "s")
    source.add("private", "private")
    source.add("other", "o")
    var loader = Streaming.Loader.create({manual: true, maxReadsInFlight: 1})
    let io: Streaming.ISource = ref source
    let ready  = loader.request({source: io, resource: "ready", size: 5})
    discard pumped(ref loader)
    source.advance()
    discard pumped(ref loader)
    Swag.require(loader.state(ready) == .Ready)

    let missing   = loader.request({source: io, resource: "missing", size: 1, priority: 10})
    let shared    = loader.request({source: io, resource: "shared", size: 1, priority: 1})
    let exclusive = loader.request({source: io, resource: "private", size: 7, priority: 1})
    let other     = loader.request({source: io, resource: "other", size: 1, priority: 3})
    let after: [4] Streaming.Request = [ready, missing, shared, exclusive]
    let failed    = loader.request({after: after, priority: 6, decode: func(_: *Streaming.DecodeContext) {}})
    loader.release(ready)
    loader.release(missing)
    loader.release(exclusive)

    discard pumped(ref loader)
    source.advance()
    discard pumped(ref loader)
    Swag.require(loader.state(failed) == .Failed and loader.error(failed) == "missing range")
    Swag.require(loader.stats().stagingBytes == 1)
    Swag.require(source.submitted.count == 3 and source.submitted[2] == "other@0")

    source.advance()
    discard pumped(ref loader)
    source.advance()
    discard pumped(ref loader)
    Swag.require(loader.state(other) == .Ready and cast(string, loader.data(other)) == "o")
    Swag.require(loader.state(shared) == .Ready and cast(string, loader.data(shared)) == "s")
    Swag.require(source.submitted.count == 4 and source.submitted[3] == "shared@0")
    loader.release(shared)
    loader.release(other)
    Swag.require(loader.stats().stagingBytes == 0 and loader.isIdle())
    Swag.require(loader.state(failed) == .Failed and loader.error(failed) == "missing range")
    loader.release(failed)
}

// A failure reaches the requests that depend on the failed one, and a failing decode fails its
// request.
#test
{
    var source: FakeSource
    source.add("header", "H")
    source.add("body", "B")
    source.failOn("header")
    var loader = Streaming.Loader.create({manual: true})
    let header = loader.request({source: ref source, resource: "header", size: 1})
    var after: [1] Streaming.Request = [header]
    let body   = loader.request({source: ref source, resource: "body", size: 1, after: after})
    let copy   = loader.request({after: [header, header]})
    discard pumped(ref loader)
    source.flush()
    let delivered = pumped(ref loader)
    Swag.require(delivered.count == 3)
    Swag.require(loader.state(header) == .Failed and loader.error(header) == "injected failure")
    Swag.require(loader.state(body) == .Failed and loader.stats().failed == 3)
    let failure = loader.requestFailure(body)
    Swag.require(failure.kind == .DependencyRead and failure.message == "injected failure")

    let copyFailure = loader.requestFailure(copy)
    Swag.require(copyFailure.kind == failure.kind and copyFailure.message == failure.message)

    let broken = func(_: *Streaming.DecodeContext) fail { fail Errors.InvalidFormatError{"bad bytes"} }
    let other  = loader.request({source: ref source, resource: "body", size: 1, decode: broken})
    discard pumped(ref loader)
    source.flush()
    discard pumped(ref loader)
    Swag.require(loader.state(other) == .Failed and loader.error(other).count > 0)
    loader.release(header)
    loader.release(body)
    loader.release(copy)
    loader.release(other)
    Swag.require(loader.stats().stagingBytes == 0)
}

// Data held by ready requests counts against the staging budget, and stops new reads until it is
// released.
#test
{
    var source: FakeSource
    source.add("a", "aaaaaaaa")
    source.add("b", "bbbbbbbb")
    var loader = Streaming.Loader.create({manual: true, stagingBudget: 10})
    let a      = loader.request({source: ref source, resource: "a", size: 8, priority: 2})
    let b      = loader.request({source: ref source, resource: "b", size: 8, priority: 1})
    discard pumped(ref loader)
    source.flush()
    discard pumped(ref loader)
    source.flush()
    discard pumped(ref loader)
    Swag.require(loader.state(a) == .Ready and loader.state(b) == .Queued)
    Swag.require(source.submitted.count == 1 and loader.stats().peakStagingBytes == 8)
    loader.release(a)
    discard pumped(ref loader)
    source.flush()
    discard pumped(ref loader)
    Swag.require(loader.state(b) == .Ready)
    loader.release(b)
}

// Retaining one result leaves room for small reads even with a larger request at the head.
#test
{
    var source: FakeSource
    source.add("held", "hhhhhh")
    source.add("large", "llllll")
    source.add("base", "bbbb")
    source.add("detail", "d")
    var loader = Streaming.Loader.create({manual: true, stagingBudget: 10, maxReadsInFlight: 2})
    let held   = loader.request({source: ref source, resource: "held", size: 6})
    discard pumped(ref loader)
    source.flush()
    discard pumped(ref loader)
    Swag.require(loader.state(held) == .Ready)

    let large  = loader.request({source: ref source, resource: "large", size: 6, priority: 3})
    let detail = loader.request({source: ref source, resource: "detail", size: 1, priority: 1})
    let base   = loader.request({source: ref source, resource: "base", size: 4, priority: 2})
    discard pumped(ref loader)
    source.flush()
    discard pumped(ref loader)
    Swag.check(loader.state(large) == .Queued and loader.state(detail) == .Queued)
    Swag.check(loader.state(base) == .Ready and cast(string, loader.data(base)) == "bbbb")

    // Freeing the retained result lets the highest priority read win again.
    loader.release(held)
    discard pumped(ref loader)
    Swag.check(loader.state(large) == .Reading and loader.state(detail) == .Queued)
    source.flush()
    discard pumped(ref loader)
    Swag.check(cast(string, loader.data(large)) == "llllll")
    Swag.check(loader.stats().peakStagingBytes <= 10)

    loader.release(base)
    loader.release(large)
    discard pumped(ref loader)
    source.flush()
    discard pumped(ref loader)
    Swag.check(cast(string, loader.data(detail)) == "d")
    loader.release(detail)
    Swag.check(loader.stats().stagingBytes == 0)
}

// A read larger than the whole budget starts beside data that its owner keeps, one at a time.
// Smaller reads then wait until the budget is respected again.
#test
{
    var source: FakeSource
    source.add("held", "hh")
    source.add("huge", "uuuuuuuuuuuu")
    source.add("second", "ssssssssssss")
    source.add("small", "m")
    var loader = Streaming.Loader.create({manual: true, stagingBudget: 10, maxReadsInFlight: 4})
    let held   = loader.request({source: ref source, resource: "held", size: 2})
    discard pumped(ref loader)
    source.flush()
    discard pumped(ref loader)
    Swag.require(loader.state(held) == .Ready and loader.canStageSource(12))

    let huge   = loader.request({source: ref source, resource: "huge", size: 12, priority: 3})
    let second = loader.request({source: ref source, resource: "second", size: 12, priority: 2})
    let small  = loader.request({source: ref source, resource: "small", size: 1, priority: 1})
    discard pumped(ref loader)
    Swag.check(loader.state(huge) == .Reading and loader.state(second) == .Queued and loader.state(small) == .Queued)
    Swag.check(not loader.canStageSource(12) and not loader.canStageSource(1))
    source.flush()
    discard pumped(ref loader)
    Swag.check(loader.state(huge) == .Ready and loader.state(second) == .Queued)

    loader.release(huge)
    for _ in 3
    {
        discard pumped(ref loader)
        source.flush()
    }

    discard pumped(ref loader)
    Swag.check(loader.state(second) == .Ready)
    loader.release(second)
    loader.release(held)
    for _ in 3
    {
        discard pumped(ref loader)
        source.flush()
    }

    discard pumped(ref loader)
    Swag.check(loader.state(small) == .Ready)
    loader.release(small)
    Swag.check(loader.stats().stagingBytes == 0)
}

// Lets the test release a handle after admission, with no I/O completion.
struct ManualWaitSource
{
    source:  FakeSource
    mutex:   Mutex
    entered: Core.Sync.Event
    resume:  Core.Sync.Event
}

impl ManualWaitSource
{
    mtd flush()
    {
        .mutex.lock()
        defer .mutex.unlock()
        .source.flush()
    }
}

impl Streaming.ISource for ManualWaitSource
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Streaming.Read), completions: *Streaming.CompletionQueue)
    {
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            let source: Streaming.ISource = ref .source
            source.submit(reads, completions)
        }

        .entered.signal()
        .resume.wait()
    }
}

// A manual wait must retry admission after freeing a ready result, or return when its
// queued request is released. The sentinel read stays in flight until the wait returns.
#test
{
    if Swag.jit()
    {
        return
    }

    for cancel in [false, true]
    {
        var source: Streaming.MemorySource
        source.add("held", "hhhh")
        source.add("target", "tt")
        var sentinel = ManualWaitSource{entered: Core.Sync.Event.create(), resume: Core.Sync.Event.create()}
        sentinel.source.add("sentinel", "s")
        var loader = Streaming.Loader.create({manual: true, stagingBudget: 5, maxReadsInFlight: 2})
        let held   = loader.request({source: ref source, resource: "held", size: 4})
        loader.waitFor(held)

        let target   = loader.request({source: ref source, resource: "target", size: 2, priority: 1})
        let released = cancel ? target : held
        let pending  = loader.request({source: ref sentinel, resource: "sentinel", size: 1, priority: 3})
        let loads    = ref loader
        var waiter: Core.Threading.Thread
        expect waiter.init(func|loads, target|(_: *const Core.Threading.Thread) { loads.waitFor(target) })
        expect waiter.start()

        sentinel.entered.wait()
        sentinel.resume.signal()

        // The waiter parks with no read able to complete.
        Core.Threading.waitUntil("the manual wait parks", func|loads|()->bool => loads.manualParked.load() == 1)
        loader.release(released)
        waiter.wait()

        sentinel.flush()
        discard pumped(ref loader)
        Swag.require(loader.state(released) == .Released)
        Swag.require(loader.state(pending) == .Ready)
        Swag.require(cancel ? loader.state(target) == .Released : cast(string, loader.data(target)) == "tt")
        loader.release(target)
        loader.release(held)
        loader.release(pending)
    }
}

// Manual callers share the decoder limit, including while a cancelled callback unwinds.
#test
{
    if Swag.jit()
    {
        return
    }

    for cancel in [false, true]
    {
        var loader  = Streaming.Loader.create({manual: true, maxDecodesInFlight: 1})
        var entered = Core.Sync.Event.create()
        var resume  = Core.Sync.Event.create()
        let inside  = ref entered
        let outside = ref resume
        let first   = loader.request({priority: 2, decode: func|inside, outside|(_: *Streaming.DecodeContext)
        {
            inside.signal()
            outside.wait()
        }})
        let second = loader.request({priority: 1, decode: func(context: *Streaming.DecodeContext) { context.output.add("ready") }})

        let loads = ref loader
        var worker: Core.Threading.Thread
        expect worker.init(func|loads, first|(_: *const Core.Threading.Thread) { loads.waitFor(first) })
        expect worker.start()
        entered.wait()
        if cancel
        {
            loader.release(first)
        }

        let early   = pumped(ref loader)
        let waiting = loader.state(second)
        resume.signal()
        loader.waitFor(second)
        worker.wait()

        Swag.require(early.isEmpty() and waiting == .Waiting)
        Swag.require(cast(string, loader.data(second)) == "ready")
        let finished = pumped(ref loader)
        Swag.require(cancel ? finished.toSlice() == [second] : finished.toSlice() == [first, second])
        loader.release(first)
        loader.release(second)
    }
}

// Finishing the requested decode returns the wait even if a different callback
// is queued behind it. The next pump can still run and deliver that callback.
#test
{
    if Swag.jit()
    {
        return
    }

    var loader = Streaming.Loader.create({manual: true})
    var resume = Core.Sync.Event.create()
    let gate   = ref resume
    let first  = loader.request({priority: 2, decode: func(context: *Streaming.DecodeContext) { context.output.add("first") }})
    let second = loader.request({priority: 1, decode: func|gate|(context: *Streaming.DecodeContext)
    {
        gate.wait()
        context.output.add("second")
    }})

    let loads = ref loader
    var waiter: Core.Threading.Thread
    expect waiter.init(func|loads, first|(_: *const Core.Threading.Thread) { loads.waitFor(first) })
    expect waiter.start()

    // The wait returns while the callback queued behind it still holds.
    waiter.wait()
    let pending = loader.state(second)
    resume.signal()

    Swag.require(pending == .Waiting and cast(string, loader.data(first)) == "first")
    let delivered = pumped(ref loader)
    Swag.require(delivered.toSlice() == [first, second] and cast(string, loader.data(second)) == "second")
    loader.release(first)
    loader.release(second)
}

// A request linked by a dependency starts beyond the budget when only the data held for its chain
// fills it, and waits like any read while its owners hold the rest.
#test
{
    var source: Streaming.MemorySource
    source.add("held", "HHHH")
    source.add("header", "hh")
    source.add("body", "bbb")
    let joined = func(context: *Streaming.DecodeContext)
    {
        context.output.add(context.dependency(0))
        context.output.add(context.input)
    }

    var loader = Streaming.Loader.create({manual: true, stagingBudget: 4})
    let held   = loader.request({source: ref source, resource: "held", size: 4})
    loader.waitFor(held)
    let header = loader.request({source: ref source, resource: "header", size: 2})
    var after: [1] Streaming.Request = [header]
    let body   = loader.request({source: ref source, resource: "body", size: 3, after: after, decode: joined})
    for _ in 3
    {
        discard pumped(ref loader)
    }

    Swag.require(loader.state(header) == .Queued and loader.state(body) == .Queued)
    loader.release(held)
    loader.waitFor(body)
    Swag.require(cast(string, loader.data(body)) == "hhbbb" and loader.stats().peakStagingBytes == 7)
    loader.release(header)
    loader.release(body)
    Swag.require(loader.stats().stagingBytes == 0)
}

// A Zstandard range is decompressed before it is delivered.
#test
{
    let text   = "streaming streaming streaming streaming"
    let packed = Compress.Zstd.compress(text)
    var source: Streaming.MemorySource
    source.add("packed", packed.toSlice())
    var loader  = Streaming.Loader.create({manual: true})
    let request = loader.request({source: ref source, resource: "packed", size: packed.count, codec: .Zstd, outputSize: cast([..] const u8, text).count})
    loader.waitFor(request)
    Swag.require(cast(string, loader.data(request)) == text)
    loader.release(request)
}

// The file source reads byte ranges of a file with each backend, and reports a missing file.
#test
{
    let path = makeTestPath("streaming")
    defer catch File.delete(path)
    expect File.writeAllBytes(path, "0123456789")
    for backend in fileSourceBackends()
    {
        var files   = Streaming.FileSource.create({backend: backend})
        var loader  = Streaming.Loader.create()
        let range   = loader.request({source: ref files, resource: path, offset: 3, size: 4})
        let missing = loader.request({source: ref files, resource: "/nonexistent/streaming/file", size: 1})
        loader.waitFor(range)
        loader.waitFor(missing)
        Swag.require(cast(string, loader.data(range)) == "3456" and loader.state(missing) == .Failed)
        var delivered: Array!{Streaming.Request}
        loader.pump(ref delivered)
        Swag.require(delivered.count == 2)
        loader.release(range)
        loader.release(missing)
    }
}

// Batches of two queues sharing a file source thread or ring each return to the queue they came with.
#test
{
    let path = makeTestPath("streaming-queues")
    defer catch File.delete(path)
    expect File.writeAllBytes(path, "0123456789")
    for backend in fileSourceBackends()
    {
        var files = Streaming.FileSource.create({backend: backend, threads: 1})
        var bytes:  [16] u8
        var reads:  [16] Streaming.Read
        var queues: [2] Streaming.CompletionQueue
        for owner in 2
        {
            var batch: Array!{*Streaming.Read}
            for i in 8
            {
                with reads[owner * 8 + i]
                {
                    .resource    = String.from(path)
                    .offset      = i
                    .size        = 1
                    .outputSize  = 1
                    .destination = bytes[owner * 8 + i to owner * 8 + i]
                }

                batch.add(ref reads[owner * 8 + i])
            }

            let source: Streaming.ISource = ref files
            source.submit(batch.toSlice(), ref queues[owner])
        }

        let first  = ref queues[0]
        let second = ref queues[1]
        Swag.helpUntil(func|first, second|()->bool
        {
            var count = 0_u64
            for queue in [first, second]
            {
                queue.mutex.lock()
                count += queue.reads.count
                queue.mutex.unlock()
            }

            return count == 16
        })
        Swag.helpUntil(func|first, second|()->bool => first.active.load() == 0 and second.active.load() == 0)

        for owner in 2
        {
            Swag.require(queues[owner].reads.count == 8)
            for read in queues[owner].reads
            {
                Swag.require(not read.failed and read >= ref reads[owner * 8] and read <= ref reads[owner * 8 + 7])
            }
        }
    }
}

// Successive reads land in the same staging block, which outlives the requests.
#test
{
    var source: Streaming.MemorySource
    source.add("a", "first")
    source.add("b", "other")
    var loader = Streaming.Loader.create({manual: true})
    let a      = loader.request({source: ref source, resource: "a", size: 5})
    loader.waitFor(a)
    let first = loader.data(a).buffer
    Swag.require(cast(string, loader.data(a)) == "first")
    loader.release(a)
    let b = loader.request({source: ref source, resource: "b", size: 5})
    loader.waitFor(b)
    Swag.require(cast(string, loader.data(b)) == "other" and loader.data(b).buffer == first)
    loader.release(b)
    Swag.require(loader.stats().stagingBytes == 0 and loader.stats().stagingCapacity == 4096)
}

// Free staging blocks are kept only within the budget left beside the data held.
#test
{
    var bytes: Array!{u8}
    bytes.resize(12 * 1024)
    var source: Streaming.MemorySource
    source.add("large", bytes.toSlice())
    source.add("small", bytes.toSlice()[0 until 8 * 1024])
    let copy = func(context: *Streaming.DecodeContext) fail
    {
        context.output.add(context.input)
    }

    var loader = Streaming.Loader.create({manual: true, stagingBudget: 16 * 1024})
    let large  = loader.request({source: ref source, resource: "large", size: 12 * 1024})
    loader.waitFor(large)
    loader.release(large)
    Swag.require(loader.stats().stagingCapacity == 12 * 1024)

    // The small read needs a block of its own class, and the large one no longer fits beside it.
    let small = loader.request({source: ref source, resource: "small", size: 8 * 1024, decode: copy})
    loader.waitFor(small)
    Swag.require(loader.data(small).count == 8 * 1024)
    Swag.require(loader.stats().stagingBytes == 8 * 1024 and loader.stats().stagingCapacity == 8 * 1024)
    loader.release(small)
    Swag.require(loader.stats().stagingBytes == 0 and loader.stats().stagingCapacity == 8 * 1024)
}

// A worker takes the next ready decode while another remains occupied. Cancelling an
// earlier queued decode must remove it from the queue without running its callback.
#test
{
    if Swag.jit()
    {
        return
    }

    var startedLong  = Core.Sync.Event.create()
    var releaseLong  = Core.Sync.Event.create()
    var startedShort = Core.Sync.Event.create()
    var releaseShort = Core.Sync.Event.create()
    var next         = Core.Sync.Event.create()
    var cancelledRan: AtomicFlag
    var loader       = Streaming.Loader.create({submitOnWorker: true}, "Test Loader", decodeWorkers: 2)
    defer
    {
        releaseLong.signal()
        releaseShort.signal()
    }

    let long = loader.request({decode: func|ref startedLong, ref releaseLong|(_: *Streaming.DecodeContext) fail
    {
        startedLong.signal()
        releaseLong.wait()
    }})
    startedLong.wait()
    let short = loader.request({decode: func|ref startedShort, ref releaseShort|(_: *Streaming.DecodeContext) fail
    {
        startedShort.signal()
        releaseShort.wait()
    }})
    startedShort.wait()

    let cancelled = loader.request({priority: 20, decode: func|ref cancelledRan|(_: *Streaming.DecodeContext) { cancelledRan.raise() }})
    let third     = loader.request({priority: 10, decode: func|ref next|(_: *Streaming.DecodeContext) { next.signal() }})
    Swag.require(loader.state(cancelled) == .Waiting and loader.state(third) == .Waiting)
    loader.release(cancelled)

    releaseShort.signal()

    // The long decode still holds its worker: the other one takes the queued request.
    next.wait()
    releaseLong.signal()
    loader.waitFor(long)
    loader.waitFor(short)
    loader.waitFor(third)
    Swag.require(loader.state(cancelled) == .Released and
                 loader.stats().cancelled == 1 and
                 not cancelledRan.isRaised())
    loader.release(long)
    loader.release(short)
    loader.release(third)
}

// A decoder can give back its source range before it returns. A second ticket
// keeps the same range alive until its own release.
#test
{
    for shared in [false, true]
    {
        var source: Streaming.MemorySource
        source.add("mesh", "geometry")
        var loader = Streaming.Loader.create({manual: true})
        let read = loader.request({source: ref source, resource: "mesh", size: 8})
        loader.waitFor(read)
        let other = shared ? loader.retainReady(read) : Streaming.Request{}
        let decode = loader.request({after: [read], decode: func|ref loader, shared|(context: *Streaming.DecodeContext) fail
        {
            Swag.require(cast(string, context.dependency(0)) == "geometry")
            let before = loader.stats().stagingCapacity
            context.releaseSourceRanges()
            Swag.check(context.dependencyCount() == 0)
            Swag.check(loader.stats().stagingCapacity == (shared ? before : 0))
            context.output.add("decoded")
        }})
        loader.release(read)
        loader.waitFor(decode)
        Swag.check(cast(string, loader.data(decode)) == "decoded")
        if shared
        {
            Swag.check(cast(string, loader.data(other)) == "geometry")
            loader.release(other)
        }

        loader.release(decode)
    }
}

// Counts how many submissions run one inside the other.
struct DepthSource
{
    source:  Streaming.MemorySource
    nested:  AtomicValue!{u32}
    deepest: AtomicValue!{u32}
}

impl Streaming.ISource for DepthSource
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Streaming.Read), completions: *Streaming.CompletionQueue)
    {
        let depth = .nested.add(1) + 1
        .deepest.store(Math.max(.deepest.load(), depth))
        let inner: Streaming.ISource = ref .source
        inner.submit(reads, completions)
        discard .nested.sub(1)
    }
}

// A source that completes its reads inside `submit` lets each load start the next one on the same thread, and so does a pool
// without workers for the decodes. The loads run one after the other, not one inside the other.
#test
{
    const Loads = 200_u64
    var source: DepthSource
    source.source.add("data", "x")
    var lowest, highest: AtomicValue!{u64}
    lowest.store(Swag.U64.Max)
    var loader = Streaming.Loader.create({maxReadsInFlight: 1, maxDecodesInFlight: 1})
    var requests: Array!{Streaming.Request}

    // The only read slot is taken until every load is queued.
    var held: FakeSource
    held.add("first", "x")
    let first = loader.request({source: ref held, resource: "first", size: 1})
    for index in Loads
    {
        requests.add(loader.request({source: ref source, resource: "data", size: 1, key: index + 1, decode: func|ref lowest, ref highest|(context: *Streaming.DecodeContext) fail
        {
            // The address of a local gives the depth of the stack.
            var here: u8
            let place = cast(u64, cast(*const void, ref here))
            lowest.store(Math.min(lowest.load(), place))
            highest.store(Math.max(highest.load(), place))
            context.output.add(context.input)
        }}))
    }

    Swag.require(source.deepest.load() == 0)
    held.advance()
    loader.waitFor(first)
    loader.release(first)
    for request in requests
    {
        loader.waitFor(request)
        Swag.require(cast(string, loader.data(request)) == "x")
        loader.release(request)
    }

    Swag.require(loader.isIdle())
    Swag.require(source.deepest.load() < 10, "a read runs inside the submission of another")
    Swag.require(Swag.workerCount() != 0 or highest.load() - lowest.load() < 64 * 1024, "a decode runs inside another")
}

// The first ticket owns the destination when raw and classic cluster readers share a key.
#test
{
    var source: FakeSource
    source.add("page", "abcd")
    var loader = Streaming.Loader.create({manual: true})
    let input: Streaming.ISource = ref source
    var buffer: [4] u8
    var releases: Swag.AtomicValue!{u32}
    let retired = ref releases
    let returned = func|retired|() { discard retired.add(1) }

    for mappedFirst in [false, true]
    {
        let desc = Streaming.RequestDesc{source: input, resource: "page", size: 4, key: 12}
        let first = mappedFirst ? loader.requestIntoOrJoin(desc, buffer, returned) : loader.request(desc)
        let second = mappedFirst ? loader.request(desc) : loader.requestIntoOrJoin(desc, buffer, returned)
        let expected = 1_u32
        Swag.require(releases.load() == expected)
        var delivered: Array!{Streaming.Request}
        loader.pump(ref delivered)
        Swag.require(source.heldCount() == 1)
        source.flush()
        loader.pump(ref delivered)
        let a = loader.data(first)
        let b = loader.data(second)
        Swag.require(a.count == 4 and a.buffer == b.buffer)
        Swag.require((a.buffer == buffer[0 to].buffer) == mappedFirst)
        Swag.require(cast(string, a) == "abcd")
        loader.release(first)
        Swag.require(releases.load() == expected)
        loader.release(second)
        Swag.require(releases.load() == (mappedFirst ? 2 : 1))
    }

    Swag.require(loader.stats().coalesced == 2)
}
