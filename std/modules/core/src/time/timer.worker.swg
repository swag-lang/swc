#global namespace Time
#global #[Swag.StrictSafety]

internal struct TimerWorker
{
    thread:    TimerThread
    allocator: maybe Swag.IAllocator

    late callback: func(*Timer)
    context:       Swag.Context     // Settings and user values of the callbacks.
    mutex:         Swag.Mutex
    changed:       Swag.Condition

    #[Swag.GuardedBy("mutex")]
    stopped: bool

    elapsed:              Stopwatch
    intervalMilliseconds: u64
    deadlineMilliseconds: u64
    periodic:             bool
}

private func runTimerCallback(state: *TimerWorker)
{
    // Each callback gets fresh mutable runtime state; the stored context contains only settings and user values.
    let previous = Swag.getContext()
    defer
    {
        #[Swag.Trusted("It is the context that this thread had, and the one of the callback ends only after this")]
        {
            Swag.setContext(previous)
        }
    }

    var context = state.context
    #[Swag.Trusted("The context is a variable of this function, which puts the previous one back at its end")]
    {
        Swag.setContext(context)
    }

    defer context.tempAllocator.release()
    defer context.releaseErrorStorage()
    var shown: Timer     // What the callback receives, since the timer itself can move.
    state.callback(ref shown)
}

// Runs the callbacks of a timer until its release. It is the body of the thread that this timer owns.
internal func runTimerWorker(state: *TimerWorker)
    where waits
{
    Threading.enterFaultStack()
    defer Threading.leaveFaultStack()
    defer Swag.releaseAllocatorThreadCache()
    for
    {
        scope
        {
            Sync.scopedLock(ref state.mutex)
            while not state.stopped
            {
                let now = state.elapsed.elapsedMilliseconds()
                if now >= state.deadlineMilliseconds
                {
                    break
                }

                let remaining = state.deadlineMilliseconds - now
                discard state.changed.waitFor(ref state.mutex, cast(u32, remaining))
            }

            if state.stopped
            {
                return
            }
        }

        runTimerCallback(state)
        if not state.periodic
        {
            return
        }

        // Preserve the original cadence, coalescing periods missed while the callback ran.
        state.deadlineMilliseconds += state.intervalMilliseconds
        let now = state.elapsed.elapsedMilliseconds()
        if state.deadlineMilliseconds <= now
        {
            let missedPeriods = (now - state.deadlineMilliseconds) / state.intervalMilliseconds + 1
            state.deadlineMilliseconds += missedPeriods * state.intervalMilliseconds
        }
    }
}

internal func createTimerWorker(callback: func(*Timer), delayMilliseconds: u32, periodic: bool)->*TimerWorker fail
    where result from nothing
{
    // The timer can last longer than the block that creates it, and than the allocator of this block.
    let context   = Swag.getContext()
    let allocator = unwrap (context.defaultAllocator orelse context.allocator)
    let state     = Memory.new!{TimerWorker}(allocator)
    defer #fail Memory.delete(state, allocator)

    state.allocator            = allocator
    state.callback             = callback
    state.context              = deref context
    state.intervalMilliseconds = delayMilliseconds
    state.deadlineMilliseconds = delayMilliseconds
    state.periodic             = periodic
    state.elapsed.start()

    // Keep the settings, but give the callbacks independent mutable storage.
    with state.context
    {
        let tempCapacity  = .tempAllocator.capacity
        let errorCapacity = .errorAllocator.capacity

        .resetThreadState()
        .allocator = allocator
        .tempAllocator.setCapacity(tempCapacity, allocator)
        .errorAllocator.setCapacity(errorCapacity, allocator)
    }

    try startTimerThread(state)
    return state
}

// Stops the worker, and returns when its thread has ended.
internal func stopTimerWorker(state: *TimerWorker)
    where waits
{
    scope
    {
        Sync.scopedLock(ref state.mutex)
        state.stopped = true
        state.changed.wake()
    }

    joinTimerThread(state)
}
