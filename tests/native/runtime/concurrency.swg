#global private

// The runtime concurrency surface, exercised where it has real worker threads. Compile-time
// execution runs every unit on the submitting thread, so only a native run can tell the two
// apart.

// A lock keeps one writer at a time on storage several partitions write.
#test
{
    var mutex: Swag.Mutex
    var count = 0_u64

    parallel for |ref mutex, ref count| 500
    {
        Swag.scopedLock(ref mutex)
        count += 1
    }

    Swag.require(count == 500)
}

// A read-write lock admits readers together and a writer alone.
#test
{
    var lock:    Swag.RWLock
    var value = 0_u64
    var readSum: Swag.AtomicValue!{u64}

    lock.lock()
    value = 7
    lock.unlock()

    parallel for |ref lock, ref value, ref readSum| 200
    {
        Swag.scopedLockShared(ref lock)
        readSum.add(value)
    }

    Swag.require(readSum.load() == 1400)
    Swag.require(lock.tryLock())
    lock.unlock()
}

// A failed acquisition must report false even when the host only writes the low return byte.
#test
{
    var mutex: Swag.Mutex
    mutex.lock()
    let acquired = mutex.tryLock()
    mutex.unlock()
    Swag.require(not acquired)
}

#test
{
    var lock: Swag.RWLock
    lock.lock()
    let acquiredWriter = lock.tryLock()
    let acquiredReader = lock.tryLockShared()
    lock.unlock()
    Swag.require(not acquiredWriter and not acquiredReader)
}

// A condition publishes a state change to a waiter that rechecks its predicate.
#test
{
    var mutex:     Swag.Mutex
    var published: Swag.Condition
    var ready = false
    var task:      Swag.Task

    task.submit(func|ref mutex, ref published, ref ready|()
    {
        mutex.lock()
        ready = true
        mutex.unlock()
        published.wakeAll()
    })

    // The submitting thread cannot run ready work while it is blocked on a condition, so a worker
    // runs the task. The launcher stops a test that hangs.
    mutex.lock()
    while not ready
    {
        published.wait(ref mutex)
    }

    mutex.unlock()

    task.wait()
    Swag.require(ready)
}

// Rejecting permit overflow leaves the semaphore usable and preserves its count.
#test
{
    var permits: Swag.Semaphore
    permits.setPermits(Swag.U32.Max)
    let result = Swag.catchPanic(func|ref permits|() { permits.release() })
    Swag.require(result.raised and result.message() == "semaphore permit count overflow")
    let acquired = permits.tryAcquire()
    Swag.require(acquired)
    permits.release()
    permits.setPermits(1)
    let last  = permits.tryAcquire()
    let empty = permits.tryAcquire()
    Swag.require(last and not empty)
}

// A semaphore hands out exactly its permits.
#test
{
    var permits:  Swag.Semaphore
    var inFlight: Swag.AtomicValue!{u32}
    var peak:     Swag.AtomicValue!{u32}
    permits.setPermits(2)

    parallel for |ref permits, ref inFlight, ref peak| 64
    {
        permits.acquire()
        let now = inFlight.add(1) + 1

        var seen = peak.load()
        while now > seen and peak.compareExchange(seen, now) != seen
        {
            seen = peak.load()
        }

        inFlight.sub(1)
        permits.release()
    }

    Swag.require(inFlight.load() == 0)
    Swag.require(peak.load() >= 1 and peak.load() <= 2)
}

// A barrier with one participant completes each phase on arrival.
//
// A barrier among several participants belongs to threads that are all running, not to pooled
// tasks: the pool decides how many run at once, so participants that wait for each other can
// wait for one that has not started. That case is exercised where dedicated executors exist.
#test
{
    var barrier: Swag.Barrier
    var phases = 0_u32
    barrier.setParticipants(1)

    for _ in 3
    {
        if barrier.arrive()
        {
            phases += 1
        }
    }

    Swag.require(phases == 3)
}

// A group joins every child before its scope ends, and a cancelled group is a request its
// children read.
#test
{
    var done: Swag.AtomicValue!{u32}

    scope
    {
        var group: Swag.TaskGroup
        for _ in 40
        {
            group.spawn(func|ref done|() { done.add(1) })
        }
    }

    Swag.require(done.load() == 40)

    var started: Swag.AtomicValue!{u32}
    scope
    {
        var group: Swag.TaskGroup
        group.cancel()
        Swag.require(group.isCancelled())
        for _ in 8
        {
            group.spawn(func|ref group, ref started|()
            {
                if group.isCancelled()
                {
                    return
                }
                started.add(1)
            })
        }
    }

    Swag.require(started.load() == 0)
}

// A task reports its own completion, and can be submitted again once it finished.
#test
{
    var runs: Swag.AtomicValue!{u32}
    var task: Swag.Task

    Swag.require(not task.isPending() and not task.isDone())

    for _ in 50
    {
        task.submit(func|ref runs|() { runs.add(1) })
        task.wait()
        Swag.require(task.isDone() and not task.isPending())
    }

    Swag.require(runs.load() == 50)
}

// A drain covers submitted work nobody is waiting on.
#test
{
    var done:  Swag.AtomicValue!{u32}
    var tasks: [24] Swag.Task

    for index in 24
    {
        tasks[index].submit(func|ref done|() { done.add(1) })
    }

    Swag.drainWork()

    for index in 24
    {
        Swag.require(tasks[index].isDone())
    }
    Swag.require(done.load() == 24)
}

// The pool exists, and asking for more workers than it runs starts them.
//
// Compile-time execution runs no worker at all, which is its own contract: the count stays zero
// and every unit runs on the submitting thread.
#test
{
    Swag.startWorkers()
    if Swag.jit()
    {
        Swag.require(Swag.workerCount() == 0)
        return
    }

    Swag.require(Swag.workerCount() >= 1)
    Swag.setWorkerCount(2)

    // The hardware and SWAG_RUNTIME_THREADS can cap the pool below the request.
    let capacity = Swag.schedulerInstance().capacity
    Swag.require(Swag.workerCount() >= (capacity < 2 ? capacity : 2))
}
