#global private

using Swag

struct JobFailure
{
    code: u32
}

// Jobs on a chain run one after the other, in the order of the edges.
#test
{
    var order: [3] u32
    var clock: AtomicValue!{u32}
    var graph: Threading.TaskGraph
    let first  = graph.add(func|ref order, ref clock|(_) { order[0] = clock.add(1) })
    let second = graph.add(func|ref order, ref clock|(_) { order[1] = clock.add(1) })
    let third  = graph.add(func|ref order, ref clock|(_) { order[2] = clock.add(1) })
    graph.precede(second, third)
    graph.precede(first, second)
    expect graph.run()
    Swag.require(order[0] == 0 and order[1] == 1 and order[2] == 2)
    Swag.require(graph.isDone() and graph.count() == 3)
}

// A job that joins many independent jobs starts after every one of them.
#test
{
    const Width = 200
    var done:  [Width] bool
    var seen:  u32
    var graph: Threading.TaskGraph
    let join = graph.add(func|ref done, ref seen|(_)
    {
        for i in Width where done[i]
        {
            seen += 1
        }
    })

    for i in Width
    {
        let node = graph.add(func|ref done, i|(_) { done[i] = true })
        graph.precede(node, join)
        graph.precede(node, join)
    }

    Swag.require((unwrap join.node).pending.load() == Width + 1)
    expect graph.run()
    Swag.require(seen == Width)
}

// A job spawns as many jobs as its load asks for, and its successors see all of them done,
// including the jobs spawned by the spawned jobs.
#test
{
    var sum:   AtomicValue!{u64}
    var total: u64
    var graph: Threading.TaskGraph
    let split = graph.add(func|ref sum|(job)
    {
        let load = 37
        for i in load
        {
            discard job.spawn(func|ref sum, i|(child)
            {
                discard sum.add(cast(u64, i))
                discard child.spawn(func|ref sum|(_) { discard sum.add(1000) })
            })
        }
    })
    let read = graph.add(func|ref sum, ref total|(_) { total = sum.load() })
    graph.precede(split, read)
    expect graph.run()
    Swag.require(total == 36 * 37 / 2 + 37 * 1000)
    Swag.require(graph.count() == 2 + 37 * 2)
}

// Jobs spawned by one job can be ordered among themselves.
#test
{
    var order: [2] u32
    var clock: AtomicValue!{u32}
    var graph: Threading.TaskGraph
    discard graph.add(func|ref order, ref clock|(job)
    {
        let later = job.spawn(func|ref order, ref clock|(_) { order[1] = clock.add(1) })
        let early = job.spawn(func|ref order, ref clock|(_) { order[0] = clock.add(1) })
        job.graph().precede(early, later)
    })
    expect graph.run()
    Swag.require(order[0] == 0 and order[1] == 1)
}

// The first failure is raised by run, and jobs that have not started are skipped.
#test
{
    var ranAfter = false
    var graph: Threading.TaskGraph
    let failing  = graph.add(func(_) fail { fail JobFailure{7} })
    let after    = graph.add(func|ref ranAfter|(_) { ranAfter = true })
    graph.precede(failing, after)

    var code = 0_u32
    catch graph.run() as e
    {
        if e is JobFailure as failure
        {
            code = failure.code
        }
    }

    Swag.require(code == 7 and not ranAfter)
}

// A cleanup runs on its selected thread after a failing job's descendants are drained.
#test
{
    let callerId = Env.Process.currentThreadId()
    var graph: Threading.TaskGraph
    var started, skipped, cleaned: bool
    let frame    = graph.add(func|ref started, ref skipped|(job)
    {
        let upload = job.spawn(func|ref started|(_) fail
        {
            started = true
            fail JobFailure{17}
        })
        let draw = job.spawn(func|ref skipped|(_) { skipped = true })
        job.graph().precede(upload, draw)
    })
    let cleanup = graph.addCaller(func|callerId, ref started, ref skipped, ref cleaned|(job)
    {
        Swag.require(Env.Process.currentThreadId() == callerId and job.isCancelled())
        Swag.require(started and not skipped)
        cleaned = true
    })
    graph.precede(frame, cleanup)
    graph.keepOnCancel(cleanup)
    var code: u32
    catch graph.run() as e
    {
        if e is JobFailure as failure
        {
            code = failure.code
        }
    }

    Swag.require(code == 17 and cleaned)

    graph.reset()
    cleaned = false
    discard graph.addCaller(func|ref cleaned|(_) { cleaned = true })
    graph.cancel()
    expect graph.run()
    Swag.require(not cleaned)
}

// A graph rebuilt after a reset reuses its storage.
#test
{
    var graph: Threading.TaskGraph
    var runs:  AtomicValue!{u32}
    for _ in 3
    {
        graph.reset()
        var previous: Threading.TaskNode
        for _ in 100
        {
            let node = graph.add(func|ref runs|(_) { discard runs.add(1) })
            if previous.isValid()
            {
                graph.precede(previous, node)
            }

            previous = node
        }

        expect graph.run()
    }

    Swag.require(runs.load() == 300 and graph.blocks.count == 2)
}

// A background graph runs beside the caller, which only checks whether it is done.
#test
{
    var loaded = false
    var graph: Threading.TaskGraph
    let load   = graph.add(func|ref loaded|(_) { loaded = true })
    graph.setPriority(load, .Background)
    graph.start()
    graph.wait()
    Swag.require(graph.isDone() and loaded)
}

// A job pinned to an executor runs on that executor's thread, in order with its other work.
#test
{
    var ran:      AtomicValue!{u32}
    var executor: Swag.Executor
    executor.start()
    defer executor.close()

    var graph: Threading.TaskGraph
    let before = graph.add(func|ref ran|(_) { discard ran.add(1) })
    let device = graph.add(func|ref ran|(_) { discard ran.add(10) })
    graph.pin(device, ref executor)
    graph.precede(before, device)
    expect graph.run()
    Swag.require(ran.load() == 11)
}

// Dependencies cross between an executor, the thread that started the graph, and pool jobs.
#test
{
    let callerId = Env.Process.currentThreadId()
    var executor: Swag.Executor
    executor.start()
    defer executor.close()

    var graph: Threading.TaskGraph
    var value: u32
    let prepare = graph.add(func|callerId, ref value|(_)
    {
        Swag.require(Env.Process.currentThreadId() != callerId)
        value = 2
    })
    graph.pin(prepare, ref executor)
    let record = graph.addCaller(func|callerId, ref value|(job)
    {
        Swag.require(Env.Process.currentThreadId() == callerId and value == 2)
        discard job.spawn(func|ref value|(_) { value *= 3 })
    })
    let submit = graph.addCaller(func|callerId, ref value|(_)
    {
        Swag.require(Env.Process.currentThreadId() == callerId and value == 6)
        value += 1
    })
    graph.precede(prepare, record)
    graph.precede(record, submit)
    graph.start()
    Swag.require(not graph.isDone())
    expect graph.join()
    Swag.require(value == 7)
}

// A job hands the rest of its work to the thread that started the graph, without waiting: the
// spawned caller jobs run there in the order of their edges, after the pool jobs they wait for,
// and the successors of the job see them done.
#test
{
    let callerId = Env.Process.currentThreadId()
    var graph: Threading.TaskGraph
    var order: [4] u32
    var clock: AtomicValue!{u32}
    let device   = graph.addCaller(func|callerId, ref order, ref clock|(job)
    {
        let pool  = job.spawn(func|ref order, ref clock|(_) { order[0] = clock.add(1) })
        let first = job.spawnCaller(func|callerId, ref order, ref clock|(_)
        {
            Swag.require(Env.Process.currentThreadId() == callerId)
            order[1] = clock.add(1)
        })
        let second = job.spawnCaller(func|callerId, ref order, ref clock|(_)
        {
            Swag.require(Env.Process.currentThreadId() == callerId)
            order[2] = clock.add(1)
        })
        job.graph().precede(pool, first)
        job.graph().precede(first, second)
    })
    let after = graph.add(func|ref order, ref clock|(_) { order[3] = clock.add(1) })
    graph.precede(device, after)
    expect graph.run()
    for index in 4
    {
        Swag.require(order[index] == index)
    }
}

// A pool job can also spawn work for the thread that started the graph.
#test
{
    let callerId = Env.Process.currentThreadId()
    var graph: Threading.TaskGraph
    var ran      = false
    discard graph.addCaller(func(_) {})
    discard graph.add(func|callerId, ref ran|(job)
    {
        discard job.spawnCaller(func|callerId, ref ran|(_) { ran = Env.Process.currentThreadId() == callerId })
    })
    expect graph.run()
    Swag.require(ran)
}

// A thread can wait for one job, running the caller jobs before it, while the rest of the graph
// goes on, and wait for the whole graph later.
#test
{
    let callerId = Env.Process.currentThreadId()
    var graph:   Threading.TaskGraph
    var release: AtomicFlag
    var prepared = 0_u32
    var finished = false
    let first    = graph.addCaller(func|callerId, ref prepared|(_)
    {
        Swag.require(Env.Process.currentThreadId() == callerId)
        prepared += 1
    })
    let gate = graph.addCaller(func|callerId, ref prepared|(_)
    {
        Swag.require(Env.Process.currentThreadId() == callerId)
        prepared += 1
    })
    let tail = graph.add(func|ref release, ref finished|(_)
    {
        while not release.isRaised()
        {
            Threading.Thread.yield()
        }

        finished = true
    })
    graph.precede(first, gate)
    graph.precede(gate, tail)

    graph.start()
    graph.waitFor(gate)
    Swag.require(prepared == 2 and not graph.isDone())
    discard release.raise()
    expect graph.join()
    Swag.require(finished)
}

// Cancelling skips pending caller work, and reset opens a new build.
#test
{
    var graph: Threading.TaskGraph
    var called  = false
    let failing = graph.add(func(_) fail { fail JobFailure{9} })
    let skipped = graph.addCaller(func|ref called|(_) { called = true })
    graph.precede(failing, skipped)

    var code = 0_u32
    catch graph.run() as e
    {
        if e is JobFailure as failure
        {
            code = failure.code
        }
    }

    Swag.require(code == 9 and not called)
    Swag.require(graph.contains(failing) and graph.contains(skipped))
    graph.reset()
    Swag.require(not graph.contains(failing) and not graph.contains(skipped))
    let rebuilt = graph.addCaller(func|ref called|(_) { called = true })
    Swag.require(graph.contains(rebuilt) and not graph.contains(failing))
    Swag.require(rebuilt != failing)
    expect graph.run()
    Swag.require(called)
}

// A latency-sensitive caller can wait for its own graph without taking an
// unrelated job, even while every shared worker is occupied.
#test
{
    if Swag.jit() or not Swag.workerCount()
    {
        return
    }

    var workers:  Array!{*Work}
    var occupied: AtomicValue!{u32}
    var release:  Core.Sync.Event
    release.init(manual: true)     // One signal releases every worker.
    var allBusy = Core.Sync.Event.create()
    let count   = Swag.workerCount()
    defer
    {
        release.signal()
        for work in workers
        {
            work.wait()
            Memory.delete(work)
        }
    }

    for _ in count
    {
        let work = Memory.new!{Work}()
        workers.add(work)
        work.submit(func|ref occupied, ref allBusy, ref release, count|()
        {
            if occupied.add(1) + 1 == count
            {
                allBusy.signal()
            }

            release.wait()
        })
    }

    allBusy.wait()
    let unrelated = Memory.new!{Work}()
    var ranUnrelated: AtomicFlag
    workers.add(unrelated)
    unrelated.submit(func|ref ranUnrelated|() { discard ranUnrelated.raise() })

    var device: Executor
    device.start()
    defer device.close()
    var graph: Threading.TaskGraph
    let step = graph.add(func||(_) { Core.Threading.Thread.sleep(Core.Time.Duration.fromMilliseconds(25)) })
    graph.pin(step, ref device)
    var shown = false
    let show  = graph.addCaller(func|ref shown|(_) { shown = true })
    graph.precede(step, show)
    graph.start()
    graph.waitFor(show, helpPool: false)
    expect graph.join(helpPool: false)
    Swag.require(shown and not ranUnrelated.isRaised())
}

// Readiness is available on caller, spawned and dependent jobs only while timing is enabled.
#test
{
    var graph: Threading.TaskGraph
    for enabled in [false, true, false]
    {
        var parentReady, childReady, nextReady: u64
        graph.setRunnableTiming(enabled)
        let parent = graph.addCaller(func|ref parentReady, ref childReady|(job)
        {
            parentReady = job.readyAt()
            discard job.spawn(func|ref childReady|(child) { childReady = child.readyAt() })
        })
        let next = graph.add(func|ref nextReady|(job) { nextReady = job.readyAt() })
        graph.precede(parent, next)
        let before = Time.monotonicTicks()
        expect graph.run()
        let after = Time.monotonicTicks()
        if enabled
        {
            Swag.require(before <= parentReady and parentReady <= childReady)
            Swag.require(childReady <= nextReady and nextReady <= after)
        }
        else
        {
            Swag.require(parentReady == 0 and childReady == 0 and nextReady == 0)
        }

        graph.reset()
    }
}

// Operations reject a handle from an earlier build even after its slot is reused.
#test
{
    var graph: Threading.TaskGraph
    let stale = graph.add(func(_) {})
    graph.reset()
    let current = graph.add(func(_) {})

    var other:    Threading.TaskGraph
    let foreign = other.add(func(_) {})
    var executor: Swag.Executor
    const Expected = "a task graph operation needs a job in its current build"
    for invalid in [stale, foreign, {}]
    {
        let priority = Swag.catchPanic(func|ref graph, invalid|() { graph.setPriority(invalid, .Normal) })
        Swag.require(priority.raised and Utf8.contains(priority.message(), Expected))
        let cleanup = Swag.catchPanic(func|ref graph, invalid|() { graph.keepOnCancel(invalid) })
        Swag.require(cleanup.raised and Utf8.contains(cleanup.message(), Expected))
        let pinned = Swag.catchPanic(func|ref graph, ref executor, invalid|() { graph.pin(invalid, ref executor) })
        Swag.require(pinned.raised and Utf8.contains(pinned.message(), Expected))
        let before = Swag.catchPanic(func|ref graph, invalid, current|() { graph.precede(invalid, current) })
        Swag.require(before.raised and Utf8.contains(before.message(), Expected))
        let after = Swag.catchPanic(func|ref graph, invalid, current|() { graph.precede(current, invalid) })
        Swag.require(after.raised and Utf8.contains(after.message(), Expected))
    }

    expect graph.run()
    for invalid in [stale, foreign, {}]
    {
        let waiting = Swag.catchPanic(func|ref graph, invalid|() { graph.waitFor(invalid) })
        Swag.require(waiting.raised and Utf8.contains(waiting.message(), Expected))
    }

    graph.waitFor(current)
    Swag.require(graph.isDone() and graph.count() == 1 and other.count() == 1)
}
