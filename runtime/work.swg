#global #[Swag.StrictSafety]
#global namespace Swag

// The lightest unit of work the runtime schedules: a closure and a priority, with no outcome.
//
// A [[Swag.Task]] keeps the value or the error its body produces, a cancellation request and a
// notification. Work that reports its end on its own -- a job of a dependency graph that releases
// the jobs after it, a partition that writes into a buffer it was given -- needs none of them,
// and with `Work` pays only for being published, claimed and run. The body cannot fail; one that
// can catches its own errors and records them where its owner looks.
//
// Like a task, the unit borrows its own storage while it is in flight: it cannot be copied, and it
// must stay alive and at one address until it is observed finished, which [[Swag.Work.wait]]
// establishes and destroying it does too. It can be submitted again once it has finished.
//
// ```swag
// var sum:  Swag.AtomicValue!{u64}
// var work: Swag.Work
// work.submit(func|ref sum|() { discard sum.add(1) })
// work.wait()
// ```
#[Swag.NoCopy]
struct Work
{
    // Scheduler state and dynamic identity.
    using node: WorkNode

    // The closure the unit runs, set at each submission.
    body: maybe func||()

    // Releases what the closure owns once it has run, or null.
    release: maybe func(*void)

    // How urgently the body competes for the processor.
    priority: TaskPriority
}

impl Work
{
    // Waits for the unit before its storage is released.
    mtd opDrop()
        where waits
    {
        .wait()
    }

    // Submits `body` for one execution on the pool, or on `executor` when one is given.
    //
    // `Background` work runs at a lower thread priority and is admitted against the process
    // budget, as for a [[Swag.Task]]. The unit must not be in flight.
    mtd submit(body: func||(), priority = TaskPriority.Normal, executor: maybe *Executor = null)
        where .body keeps body
    {
        Swag.assert(not .isPending(), "work is submitted again only once it has finished")
        .body       = body
        .priority   = priority
        .node.entry = ref workEntry
        dispatchWork(ref .node, priority, executor)
    }

    // Submits `body` for one execution, as the other form does.
    //
    // The unit owns what the closure captured with `#move`, and releases it once `body` has run.
    mtd submit(body: #move MovedFunc!{func||()}, priority = TaskPriority.Normal, executor: maybe *Executor = null)
    {
        Swag.assert(not .isPending(), "work is submitted again only once it has finished")
        .release    = body.moveInto(ref .body)
        .priority   = priority
        .node.entry = ref workEntry
        dispatchWork(ref .node, priority, executor)
    }

    // Returns whether the unit is submitted and not finished.
    mtd const isPending()->bool => isWorkPending(.node.state.load())

    // Returns whether the last submission finished.
    mtd const isDone()->bool => .node.state.load() == WorkStateDone

    // Waits until the last submission has finished; the waiting thread runs it if it is still
    // queued. Returns at once for a unit that was never submitted.
    mtd wait()
        where waits
    {
        waitWork(ref .node)
    }
}

private func workEntry(node: *WorkNode)
{
    let work = assume cast (*Work, node)
    if work.release
    {
        // What the body owns is changed and released in the storage of the unit.
        runTaskBody(func|work|()
        {
            (unwrap work.body)()
            runRelease(ref work.release, ref work.body)
        },
                    work.priority)
        return
    }

    if let body = work.body
    {
        runTaskBody(body, work.priority)
    }
}

// Submits a prepared `node` to `executor`, or to the pool when there is none.
internal func dispatchWork(node: *WorkNode, priority: TaskPriority, executor: maybe *Executor)
{
    if not executor
    {
        submitWork(node, priority == .Background)
        return
    }

    if not executor.post(node)
    {
        Swag.panic("cannot submit work while the executor is closing", #curlocation)
    }
}
