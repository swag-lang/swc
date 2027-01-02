#global private

func roomySample()->Swag.WorkPressure
{
    const GiB = 1024_u64 * 1024 * 1024
    return {cpuValid: true, memoryValid: true, totalTicks: 1000, idleTicks: 900,
            physicalBytes: 32 * GiB, availableBytes: 24 * GiB,
            commitBytes: 48 * GiB, availableCommitBytes: 32 * GiB}
}

// A capable host grows past six; external CPU, physical memory and commit pressure each contract it.
#test
{
    var budget: Swag.BackgroundBudget
    var sample = roomySample()
    for _ in 12
    {
        budget.update(sample, 22, 0)
        sample.totalTicks += 1000
        sample.idleTicks  += 900
    }
    Swag.require(budget.limit > 6 and budget.limit <= 22)

    // This process's productive CPU is not external contention.
    sample.idleTicks    = budget.previous.idleTicks
    sample.processTicks += 1000
    budget.update(sample, 22, 0)
    Swag.require(budget.limit > 6)

    sample.totalTicks += 1000
    budget.update(sample, 22, 0)
    Swag.require(budget.limit == 1)

    sample = roomySample()
    for _ in 12
    {
        budget.update(sample, 22, 0)
        sample.totalTicks += 1000
        sample.idleTicks  += 900
    }
    Swag.require(budget.limit > 6)
    sample.availableBytes = sample.physicalBytes / 16
    budget.update(sample, 22, 12)
    Swag.require(budget.limit == 1)

    sample = roomySample()
    for _ in 12
    {
        budget.update(sample, 22, 0)
        sample.totalTicks += 1000
        sample.idleTicks  += 900
    }
    Swag.require(budget.limit > 6)
    sample.availableCommitBytes = sample.commitBytes / 16
    budget.update(sample, 22, 12)
    Swag.require(budget.limit == 1)

    sample = roomySample()
    budget.update(sample, 22, 0)
    Swag.require(budget.limit <= 3)
    sample.cpuValid    = false
    sample.memoryValid = false
    let previous = budget.limit
    budget.update(sample, 22, 0)
    Swag.require(budget.limit == previous)
    budget.update(sample, 1, 0)
    Swag.require(budget.limit == 1)
}

// Large 64-bit host memory reports must not wrap the admission limit at 32 bits.
#test
{
    var sample: Swag.WorkPressure
    sample.memoryValid          = true
    sample.physicalBytes        = Swag.U64.Max
    sample.availableBytes       = Swag.U64.Max
    sample.commitBytes          = Swag.U64.Max
    sample.availableCommitBytes = Swag.U64.Max

    var budget: Swag.BackgroundBudget
    budget.limit = 8
    budget.update(sample, 22, 0)
    Swag.require(budget.limit == 8)
}

// Returns once the value is the expected one. The launcher stops a test that hangs.
func awaitValue(value: *Swag.AtomicValue!{u32}, expected: u32)
{
    while value.load() != expected
    {
        Swag.testSleep(1)
    }
}

// Reuse nodes across both queues while workers race targeted joins and nested background work.
#test
{
    Swag.setWorkerCount(4)
    var tasks: [16] Swag.Task!{u32}
    for round in 32
    {
        for index in 16
        {
            tasks[index].submit(func|index|()->u32
            {
                var child: Swag.Task!{u32}
                child.submit(func|index|()->u32 => cast(u32, index) + 1, priority: .Background)
                return expect child.take()
            }, priority: round % 2 == 0 ? Swag.TaskPriority.Background : Swag.TaskPriority.Normal)
        }
        for index in 16
        {
            let value = expect tasks[15 - index].take()
            Swag.require(value == 16 - index)
        }
    }
    Swag.drainWork()
    let scheduler = Swag.schedulerInstance()
    scheduler.mutex.lock()
    let running = scheduler.backgroundRunning
    let empty   = scheduler.backgroundHead == null and scheduler.backgroundTail == null
    scheduler.mutex.unlock()
    Swag.require(running == 0 and empty)
}

// A held background slot cannot occupy the remaining workers or let newer background tasks
// pass older ones. Targeted joins still help their child while the shared budget is full.
#test
{
    if Swag.jit()
    {
        return
    }
    Swag.setWorkerCount(4)
    Swag.startWorkers()
    Swag.drainWork()
    let scheduler = Swag.schedulerInstance()
    scheduler.mutex.lock()
    let savedBudget     = scheduler.backgroundBudget
    let savedPressureAt = scheduler.pressureAt
    scheduler.backgroundBudget.limit = 1
    scheduler.pressureAt = Swag.U64.Max
    scheduler.mutex.unlock()
    defer
    {
        scheduler.mutex.lock()
        scheduler.backgroundBudget = savedBudget
        scheduler.pressureAt       = savedPressureAt
        scheduler.mutex.unlock()
    }

    var release: Swag.AtomicFlag
    var running, foreground, completed: Swag.AtomicValue!{u32}
    var order:   [8] u32
    var first, normal, helped: Swag.Task
    var queued:  [8] Swag.Task
    defer
    {
        release.raise()
        first.wait()
        normal.wait()
        helped.wait()
        for ref task in queued
        {
            task.wait()
        }
    }

    first.submit(func|ref running, ref release|()
    {
        running.store(1)
        while not release.isRaised()
        {
            Swag.testSleep(1)
        }
    }, priority: .Background)
    awaitValue(ref running, 1)
    for index in 8
    {
        queued[index].submit(func|index, ref completed, ref order|()
        {
            let position = completed.load()
            order[position] = cast(u32, index)
            completed.store(position + 1)
        }, priority: .Background)
    }
    normal.submit(func|ref foreground|() { foreground.store(1) })

    // With a single worker, held by the first task, only the targeted join can run the normal one.
    if Swag.workerCount() >= 2
    {
        awaitValue(ref foreground, 1)
    }
    else
    {
        normal.wait()
    }

    Swag.require(foreground.load() == 1 and completed.load() == 0)

    helped.submit(func|ref foreground|() { foreground.store(2) }, priority: .Background)
    helped.wait()
    Swag.require(foreground.load() == 2 and completed.load() == 0)

    helped.submit(func|ref foreground|() { foreground.store(3) }, priority: .Background)
    let waited = helped.waitUnlessCancelled()
    Swag.require(waited and foreground.load() == 3 and completed.load() == 0)

    var demanded: [2] Swag.Task!{u32}
    for index in 2
    {
        demanded[index].submit(func|index|()->u32 => cast(u32, index), priority: .Background)
    }
    expect Swag.whenAll(demanded)
    for index in 2
    {
        let value = expect demanded[index].take()
        Swag.require(value == index)
    }
    for index in 2
    {
        demanded[index].submit(func|index|()->u32 => cast(u32, index), priority: .Background)
    }
    let winner = expect Swag.whenAny(demanded)
    Swag.require(winner < 2)
    for ref task in demanded
    {
        task.wait()
    }
    Swag.require(completed.load() == 0)

    release.raise()
    // Observe completion without claiming queued nodes, so the worker admission path is tested.
    awaitValue(ref completed, 8)
    for index in 8
    {
        Swag.require(order[index] == index)
    }
    first.wait()
    for ref task in queued
    {
        task.wait()
    }
    scheduler.mutex.lock()
    let remaining = scheduler.backgroundRunning
    scheduler.mutex.unlock()
    Swag.require(remaining == 0)
}

// Counts the calls made by work that does not run as background work.
func countNormal(count: *Swag.AtomicValue!{u32})
{
    if not Swag.getContext().background
    {
        count.add(1)
    }
}

// What background work submits is background work too: a parallel range, a task or a group that one starts never
// takes the place of normal work.
#test
{
    if Swag.jit()
    {
        return
    }
    Swag.setWorkerCount(4)
    Swag.drainWork()
    var normal, outside: Swag.AtomicValue!{u32}

    var parent: Swag.Task
    parent.submit(func|ref normal|()
    {
        countNormal(ref normal)
        parallel for |ref normal| index in 64
        {
            Swag.testSleep(cast(u32, index % 2))
            countNormal(ref normal)
        }

        var child: Swag.Task
        child.submit(func|ref normal|() { countNormal(ref normal) })
        discard child.waitUnlessCancelled()
        child.wait()
    }, priority: .Background)
    parent.wait()
    Swag.require(not Swag.getContext().background)

    // The same work from a normal task stays normal.
    var other: Swag.Task
    other.submit(func|ref outside|()
    {
        parallel for |ref outside| index in 64
        {
            Swag.testSleep(cast(u32, index % 2))
            if Swag.getContext().background
            {
                outside.add(1)
            }
        }
    })
    other.wait()
    Swag.require(outside.load() == 0)
    Swag.require(normal.load() <= 1, "only the child that a join made urgent may run as normal work")
}

// A thread outside the pool that waits for normal work never runs a background unit, however many are ready.
#test
{
    if Swag.jit()
    {
        return
    }
    Swag.setWorkerCount(4)
    Swag.drainWork()
    let waiting = Swag.getContext()
    var stolen: Swag.AtomicValue!{u32}
    var background: [64] Swag.Task
    for ref task in background
    {
        task.submit(func|ref stolen, waiting|()
        {
            if Swag.getContext() == waiting
            {
                stolen.add(1)
            }

            Swag.testSleep(1)
        }, priority: .Background)
    }

    var finished: Swag.AtomicFlag
    var frame:    Swag.Task
    frame.submit(func|ref finished|()
    {
        Swag.testSleep(10)
        finished.raise()
    })
    Swag.helpUntil(func|ref finished|()->bool => finished.isRaised())
    Swag.require(stolen.load() == 0)

    // Waiting for one of them by name still runs it here when no worker has.
    frame.wait()
    for ref task in background
    {
        task.wait()
    }
}
