#global private

// Host threads are needed here: using a Task to race first use would already start the pool.
struct SchedulerProbe
{
    context:      Swag.Context
    thread:       maybe *void
    start:        Swag.AtomicFlag
    ready:        Swag.AtomicFlag
    grow:         Swag.AtomicFlag
    scheduler:    u64
    initialCount: u32
    completed:    Swag.AtomicValue!{u32}
    invalid:      bool
}

func accumulateParallelProbe(values: *[4] u32)
{
    parallel for |values| index in 4
    {
        (deref values)[index] += cast(u32, index) + 1
    }
}

#[Swag.CallingConvention(.C)]
func probeScheduler(param: maybe *void)->u32
{
    let probe = cast(*SchedulerProbe, unwrap param)
    Swag.setContext(ref probe.context)
    defer
    {
        probe.context.tempAllocator.release()
        probe.context.errorAllocator.release()
        Swag.releaseAllocatorThreadCache()
    }

    while not probe.start.isRaised()
    {
        Swag.testYield()
    }

    probe.scheduler = cast(u64, Swag.schedulerInstance())
    Swag.setWorkerCount(1)
    probe.initialCount = Swag.workerCount()
    var values: [4] u32
    accumulateParallelProbe(ref values)
    probe.ready.raise()
    while not probe.grow.isRaised()
    {
        Swag.testYield()
    }

    let requestedMaximum = probe.initialCount > 6 ? probe.initialCount : 6_u32
    let capacity         = Swag.schedulerInstance().capacity
    let maximum          = requestedMaximum > capacity ? capacity : requestedMaximum
    var previous         = probe.initialCount
    var tasks: [4] Swag.Task
    for round in 96
    {
        if round % 8 == 0
        {
            Swag.setWorkerCount(1 + cast(u32, (round / 8)) % 6)
        }
        let count = Swag.workerCount()
        probe.invalid = probe.invalid or count < previous or count > maximum
        previous      = count

        // Reuse a body first called with one worker while other callers grow the pool.
        accumulateParallelProbe(ref values)

        for index in 4
        {
            tasks[index].submit(func|probe|() { probe.completed.add(1) })
        }
        for index in 4
        {
            tasks[3 - index].wait()
        }
    }
    for index in 4
    {
        probe.invalid = probe.invalid or values[index] != 97 * (index + 1)
    }
    return 0
}

// Race first publication, then grow the same pool while callers submit, join and read its size.
// Smaller requests must not shrink a running pool. Completion counts check every accepted task.
// A focused run starts cold; a full suite may already have started a larger pool.
func checkSchedulerPublication()
{
    if Swag.jit()
    {
        return
    }

    let allocator = Swag.getContext().allocator
    var probes: [4] SchedulerProbe
    for ref probe in probes
    {
        probe.context.allocator        = allocator
        probe.context.defaultAllocator = allocator
        probe.thread = Swag.testStartThread(ref probeScheduler, probe)
    }

    for ref probe in probes
    {
        probe.start.raise()
    }

    // Every probe has to get ready. The launcher stops a test that hangs.
    for ref probe in probes
    {
        while not probe.ready.isRaised()
        {
            Swag.testSleep(1)
        }
    }

    for ref probe in probes
    {
        probe.grow.raise()
    }

    for ref probe in probes
    {
        Swag.testJoinThread(unwrap probe.thread)
    }

    let initialCount     = probes[0].initialCount
    let requestedMaximum = initialCount > 6 ? initialCount : 6_u32
    let capacity         = Swag.schedulerInstance().capacity
    let maximum          = requestedMaximum > capacity ? capacity : requestedMaximum
    let workers = Swag.workerCount()
    Swag.assert(workers == maximum)
    for probe in probes
    {
        Swag.assert(probe.scheduler == probes[0].scheduler)
        Swag.assert(probe.initialCount >= 1 and probe.initialCount == initialCount)
        Swag.assert(not probe.invalid)
        Swag.assert(probe.completed.load() == 384)
    }
}

#test
{
    checkSchedulerPublication()
    checkSchedulerPublication()
}
