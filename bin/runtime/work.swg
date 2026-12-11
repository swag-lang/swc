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

    // How urgently the body competes for the processor.
    priority: TaskPriority
}

impl Work
{
    // Waits for the unit before its storage is released.
    mtd opDrop()
    {
        .wait()
    }

    // Submits `body` for one execution on the pool, or on `executor` when one is given.
    //
    // `Background` work runs at a lower thread priority and is admitted against the process
    // budget, as for a [[Swag.Task]]. The unit must not be in flight.
    mtd submit(body: func||(), priority = TaskPriority.Normal, executor: maybe *Executor = null)
    {
        Swag.assert(not .isPending(), "work is submitted again only once it has finished")
        .body       = body
        .priority   = priority
        .node.entry = ref workEntry
        if executor
        {
            if not executor.post(ref .node)
            {
                Swag.panic("cannot submit work while the executor is closing", #curlocation)
            }
        }
        else
        {
            submitWork(ref .node, priority == .Background)
        }
    }

    // Returns whether the unit is submitted and not finished.
    mtd const isPending()->bool => isWorkPending(.node.state.load())

    // Returns whether the last submission finished.
    mtd const isDone()->bool => .node.state.load() == WorkStateDone

    // Waits until the last submission has finished; the waiting thread runs it if it is still
    // queued. Returns at once for a unit that was never submitted.
    mtd wait() => waitWork(ref .node)
}

private func workEntry(node: *WorkNode)
{
    let work = assume cast (*Work, node)
    if let body = work.body
    {
        if work.priority == .Background
        {
            let previous = __hostThreadEnterBackground()
            runTaskBody(body)
            __hostThreadLeaveBackground(previous)
        }
        else
        {
            runTaskBody(body)
        }
    }
}
