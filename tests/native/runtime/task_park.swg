#global private

// The waits below have no deadline: the launcher stops a test that hangs.
func awaitFlag(flag: *Swag.AtomicFlag)
{
    while not flag.isRaised()
    {
        Swag.testSleep(1)
    }
}

func awaitParked(count: u32)
{
    let scheduler = Swag.schedulerInstance()
    while scheduler.joining.load() < count
    {
        Swag.testSleep(1)
    }
}

// A running task's join must park and wake even while unrelated accepted work stays blocked.
#test
{
    if Swag.jit()
    {
        return
    }
    Swag.setWorkerCount(4)
    Swag.startWorkers()
    var release, blocked, started: Swag.AtomicFlag
    var parked = false
    var blocker, target: Swag.Task
    defer
    {
        release.raise()
        blocker.wait()
    }
    // The target takes a worker first, so a machine with a single one still runs it.
    target.submit(func|ref started, ref parked|()
    {
        started.raise()
        awaitParked(1)
        parked = true
    })
    awaitFlag(ref started)
    blocker.submit(func|ref blocked, ref release|()
    {
        blocked.raise()
        while not release.isRaised()
        {
            Swag.testSleep(1)
        }
    })

    // With a single worker the blocker stays queued, which is unrelated accepted work as well.
    if Swag.workerCount() >= 2
    {
        awaitFlag(ref blocked)
    }

    target.wait()
    let blockerPending = blocker.isPending()
    release.raise()
    blocker.wait()
    Swag.require(parked)
    Swag.require(blockerPending)
    Swag.require(Swag.schedulerInstance().joining.load() == 0)
}

struct Observer
{
    context:     Swag.Context
    thread:      maybe *void
    late target: *Swag.Task
    finished:    bool
}

#[Swag.CallingConvention(.C)]
func observe(param: maybe *void)->u32
{
    let observer = cast(*Observer, unwrap param)
    Swag.setContext(ref observer.context)
    defer
    {
        observer.context.tempAllocator.release()
        observer.context.errorAllocator.release()
        Swag.releaseAllocatorThreadCache()
    }
    observer.target.wait()
    observer.finished = true
    return 0
}

// All observers of one running task wake. The task owner keeps its storage until the host
// observers join, and reuses it only after every previous observer has returned.
#test
{
    if Swag.jit()
    {
        return
    }
    Swag.setWorkerCount(4)
    var started: Swag.AtomicFlag
    var parked = false
    var target:  Swag.Task
    for _ in 8
    {
        started.reset()
        parked = false
        target.submit(func|ref started, ref parked|()
        {
            started.raise()
            awaitParked(3)
            parked = true
        })
        awaitFlag(ref started)
        var observers: [2] Observer
        let allocator = Swag.getContext().allocator
        for ref observer in observers
        {
            observer.context.allocator        = allocator
            observer.context.defaultAllocator = allocator
            observer.target                   = ref target
            observer.thread                   = Swag.testStartThread(ref observe, observer)
        }
        target.wait()
        var joined = true
        for ref observer in observers
        {
            Swag.testJoinThread(unwrap observer.thread)
            joined = joined and observer.finished
        }
        Swag.require(parked and joined)
        Swag.require(Swag.schedulerInstance().joining.load() == 0)
    }
}
