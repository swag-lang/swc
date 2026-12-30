#global namespace Swag

// One thread of its own that runs submitted tasks one at a time, in the order they were
// submitted.
//
// Work that has to stay on one thread -- a native rendering context, a codec's allocations, a
// device -- runs here instead of on the shared pool. A task submitted to an executor keeps
// everything a task offers: its outcome, its cancellation request and its notification. Pass the
// executor to [[Swag.Task.submit]].
//
// Start it before submitting to it. Closing it, or leaving its scope, runs every task already
// submitted, then stops its thread. Do not submit while it is closing: that submission panics.
// When no thread is running, including under compile-time execution, a task runs inside its
// submission; a source with [[Swag.StrictSafety]] panics there when it gives an executor that was not started, since the task
// would run beside what is bound to it. The executor holds a submitted task until it runs, so declare the tasks before the
// executor, as a group's borrowed storage is declared before the group. A task that waits for
// another task of the same executor never finishes: one thread runs them in order. A task running
// on the executor must not close it, because closing waits for that thread to finish.
//
// ```swag
// var task:     Swag.Task!{u32}
// var renderer: Swag.Executor
// renderer.start()
// defer renderer.close()
//
// task.submit(func()->u32 => 42, executor: ref renderer)
// let answer = try task.take()
// Swag.assert(answer == 42)
// ```
#[Swag.NoCopy]
struct Executor
{
    // Guards the queue and the stop request.
    mutex: Mutex

    // Wakes the thread when work arrives or the executor closes.
    ready: Condition

    // Submitted work, oldest first.
    head: maybe *WorkNode

    // The newest submitted work.
    tail: maybe *WorkNode

    // Host thread handle while the executor runs.
    handle: maybe *void

    // Set by close, read by the thread once the queue is empty.
    stopping: bool

    // How urgently the thread competes with the rest of the process.
    priority: TaskPriority

    // The thread's own runtime context.
    context: Context

    // Set by start, and cleared by close. Compile-time execution starts no thread.
    isOpen: bool
}

impl Executor
{
    // Runs every task already submitted, then stops the thread.
    mtd opDrop()
    {
        .close()
    }

    // Starts the thread. A `Background` executor runs every task below normal priority.
    //
    // Failing to start a host thread raises a panic, as failing to allocate does.
    mtd start(priority = TaskPriority.Normal)
    {
        .start("Swag Executor", priority)
    }

    // Starts the thread with a diagnostic name where the host accepts it.
    //
    // The host's naming rules are the same as for [[Swag.setCurrentThreadName]].
    // The executor still starts when the name cannot be set.
    mtd start(name: string, priority = TaskPriority.Normal)
    {
        Swag.assert(not .isStarted(), "the executor is already running")
        .priority = priority
        .stopping = false
        .isOpen   = true
        if Swag.jit()
        {
            return
        }

        prepareWorkerContext(ref .context)
        .handle = __hostThreadCreate(ref executorEntry, me)
        if not .handle
        {
            Swag.panic("cannot start the executor thread", #curlocation)
        }

        discard __hostSetThreadName(.handle, name)
    }

    // Returns whether the executor runs its own thread.
    mtd const isStarted()->bool => .handle != null

    // Runs every submitted task, then stops and joins the thread.
    //
    // Closing an executor that is not running does nothing. Do not submit work while this call
    // is in progress; that submission panics rather than being queued after the thread exits.
    mtd close()
    {
        if not .isStarted()
        {
            .isOpen = false
            return
        }

        if Swag.getContext() == ref .context
        {
            Swag.panic("an executor cannot close itself from its own thread", #curlocation)
        }

        .mutex.lock()
        .stopping = true
        .mutex.unlock()
        .ready.wakeAll()

        __hostThreadJoin(.handle)

        .mutex.lock()
        .handle = null
        .isOpen = false
        .mutex.unlock()
    }

    // Queues `node` for the thread, or runs it here when the executor has no thread.
    //
    // Returns false without accepting the node after closing has started.
    internal mtd post(node: *WorkNode)->bool
    {
        node.next     = null
        node.previous = null

        .mutex.lock()
        if .stopping and .handle != null
        {
            .mutex.unlock()
            return false
        }

        if not .isStarted()
        {
            .mutex.unlock()
            node.state.store(WorkStateRunning)
            runWork(schedulerInstance(), node, false)
            return true
        }

        // A dedicated node is never claimed by a join: it is not in the pool's ready list.
        node.state.store(WorkStateDedicated)
        if .tail
        {
            .tail.next = node
        }
        else
        {
            .head = node
        }

        .tail = node
        .mutex.unlock()
        .ready.wake()
        return true
    }

    // Takes the oldest submitted node, or returns null once the executor closes with nothing left.
    private mtd nextWork()->maybe *WorkNode
    {
        .mutex.lock()
        defer .mutex.unlock()

        while not .head and not .stopping
        {
            .ready.wait(ref .mutex)
        }

        let node = .head
        if not node
        {
            return null
        }

        .head = node.next
        if not .head
        {
            .tail = null
        }

        node.next = null
        node.state.store(WorkStateRunning)
        return node
    }
}

// Panics with `message` when `executor` was not started. The compiler calls it before a submission of a strict source.
#[Swag.NoDoc]
internal func __requireStarted(executor: maybe *Executor, message: string, location: SourceCodeLocation)
{
    if executor == null
    {
        return
    }

    executor.mutex.lock()
    let isOpen = executor.isOpen
    executor.mutex.unlock()
    if not isOpen
    {
        Swag.panic(message, location)
    }
}

#[Swag.CallingConvention(.C)]
private func executorEntry(param: maybe *void)->u32
{
    __hostEnterFaultStack()
    let executor = cast(*Executor, unwrap param)
    enterWorkerContext(ref executor.context)
    if executor.priority == .Background
    {
        discard __hostThreadEnterBackground()
    }

    let sched = schedulerInstance()
    for
    {
        let node = executor.nextWork()
        if not node
        {
            break
        }

        runWork(sched, node, false)
    }

    leaveWorkerContext(ref executor.context)
    __hostLeaveFaultStack()
    return 0
}
