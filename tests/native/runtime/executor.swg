#global private

// A dedicated executor runs its tasks one at a time, in submission order, on a thread of its own.
// Compile-time execution has no thread for it: each task then runs inside its submission.

struct ExecutorFailure
{
    code: u32
}

var g_ClosingExecutorNode: Swag.WorkNode

struct ExecutorSignal
{
    mutex:     Swag.Mutex
    condition: Swag.Condition
    raised:    bool
}

impl ExecutorSignal
{
    mtd raise()
    {
        .mutex.lock()
        .raised = true
        .mutex.unlock()
        .condition.wakeAll()
    }

    mtd wait()
    {
        .mutex.lock()
        defer .mutex.unlock()
        while not .raised
        {
            .condition.wait(ref .mutex)
        }
    }

}

// Returns once the executor is stopping. The launcher stops a test that hangs.
func awaitExecutorStopping(executor: *Swag.Executor)
{
    executor.mutex.lock()
    defer executor.mutex.unlock()
    while not executor.stopping
    {
        discard executor.ready.waitFor(ref executor.mutex, 1)
    }
}

// Tasks run in the order they were submitted, and each hands its value over.
#test
{
    var next:     Swag.AtomicValue!{u32}
    var tasks:    [8] Swag.Task!{u32}
    var executor: Swag.Executor
    executor.start()

    for ref task in tasks
    {
        task.submit(func|ref next|()->u32 => next.add(1), executor: ref executor)
    }

    for ref task, index in tasks
    {
        let order = expect task.take()
        Swag.require(order == cast(u32, index))
    }

    executor.close()
    Swag.require(not executor.isStarted())
}

// A failing task hands its error over; a cancelled one sees the request; joins never run it.
#test
{
    var failing:  Swag.Task!{u32}
    var watched:  Swag.Task!{bool}
    var executor: Swag.Executor
    executor.start(.Background)

    failing.submit(func()->u32 fail { fail ExecutorFailure{9} }, executor: ref executor)
    var errorOutcome: Swag.Error
    discard catch failing.take() into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error is ExecutorFailure)

    let self = ref watched
    watched.submit(func|self|()->bool
    {
        self.cancel()
        return Swag.isCancelled()
    }, executor: ref executor)
    Swag.require(watched.waitUnlessCancelled())
    let cancelled = expect watched.take()
    Swag.require(cancelled)

    executor.close()
}

// Closing runs every task already submitted before the thread stops.
#test
{
    var finished: Swag.AtomicValue!{u32}
    var tasks:    [4] Swag.Task
    scope
    {
        var executor: Swag.Executor
        executor.start()
        for ref task in tasks
        {
            task.submit(func|ref finished|() { finished.add(1) }, executor: ref executor)
        }
    }

    Swag.require(finished.load() == 4)
    for ref task in tasks
    {
        Swag.require(task.isDone())
    }
}

// Closing from the executor's own thread is rejected instead of joining itself.
struct ExecutorCloseProbe
{
    caught:   Swag.AtomicFlag
    task:     Swag.Task
    executor: Swag.Executor
}

#test
{
    var probe: ExecutorCloseProbe
    probe.executor.start()
    probe.task.submit(func|ref probe|()
    {
        let result = Swag.catchPanic(func|ref probe|() { probe.executor.close() })
        if result.raised
        {
            discard probe.caught.raise()
        }
    }, executor: ref probe.executor)
    expect probe.task.take()
    Swag.require(probe.caught.isRaised() == (not Swag.jit()))
    probe.executor.close()
}

// A submission during close is rejected while a task holds the executor thread open.
#test
{
    if Swag.jit()
    {
        return
    }

    Swag.setWorkerCount(2)
    var started, release, closeStarted: ExecutorSignal
    var blocker:  Swag.Task
    var executor: Swag.Executor
    var closer:   Swag.Task
    executor.start()
    defer
    {
        release.raise()
        blocker.wait()
        closer.wait()
        executor.close()
    }

    blocker.submit(func|ref started, ref release|()
    {
        started.raise()
        release.wait()
    }, executor: ref executor)
    started.wait()

    closer.submit(func|ref executor, ref closeStarted|()
    {
        closeStarted.raise()
        executor.close()
    })
    closeStarted.wait()
    awaitExecutorStopping(ref executor)
    Swag.require(blocker.isPending())

    let accepted = executor.post(ref g_ClosingExecutorNode)
    Swag.require(not accepted)
    Swag.require(executor.head == null and g_ClosingExecutorNode.state.load() == Swag.WorkStateIdle)

    release.raise()
    blocker.wait()
    closer.wait()
    Swag.require(not executor.isStarted())
}

// Interrupting a thread that is in no file operation changes nothing, whether it waits for work or never started.
#test
{
    var answer:   Swag.Task!{u32}
    var executor: Swag.Executor
    Swag.require(not executor.interrupt())
    executor.start()
    answer.submit(func()->u32 => 41, executor: ref executor)
    Swag.require((expect answer.take()) == 41)

    // The host may read files while a thread starts. Once it has answered, it only waits.
    Swag.require(not executor.interrupt())
    answer.submit(func()->u32 => 42, executor: ref executor)
    Swag.require((expect answer.take()) == 42)
    executor.close()
    Swag.require(not executor.interrupt())
}
