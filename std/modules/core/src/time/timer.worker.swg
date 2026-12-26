#global namespace Time

private struct TimerWorker
{
    nativeThread: maybe *const void
    allocator:    maybe Swag.IAllocator
    late timer:   *Timer
    mutex:        Swag.Mutex
    changed:      Swag.Condition

    #[Swag.GuardedBy("mutex")]
    stopped: bool

    elapsed:              Stopwatch
    intervalMilliseconds: u64
    deadlineMilliseconds: u64
    periodic:             bool
}

#[Swag.CallingConvention(.C)]
internal func timerWorkerEntry(param: maybe *void)->u32
{
    Threading.enterFaultStack()
    defer Threading.leaveFaultStack()
    let state = cast(*TimerWorker, unwrap param)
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
                return 0
            }
        }

        timerEntry(state.timer)
        if not state.periodic
        {
            return 0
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

internal func createTimerWorker(timer: *Timer, delayMilliseconds: u32, periodic: bool)->TimerHandle fail
{
    // The timer can last longer than the allocator of the block that creates it.
    let context   = Swag.getContext()
    let allocator = unwrap (context.defaultAllocator orelse context.allocator)
    let state     = cast(*TimerWorker, Memory.alloc(#sizeof(TimerWorker), allocator))
    Swag.init(state, 1)
    defer if state.nativeThread == null
    {
        Swag.drop(state, 1)
        Memory.free(state, #sizeof(TimerWorker), allocator)
    }

    state.allocator            = allocator
    state.timer                = timer
    state.intervalMilliseconds = delayMilliseconds
    state.deadlineMilliseconds = delayMilliseconds
    state.periodic             = periodic
    state.elapsed.start()
    state.nativeThread = try createTimerThreadNative(state)
    return state
}

internal func releaseTimerWorker(handle: TimerHandle)
    where ends handle
{
    let state = cast #unconst (*TimerWorker, unwrap handle)
    scope
    {
        Sync.scopedLock(ref state.mutex)
        state.stopped = true
        state.changed.wake()
    }

    joinTimerThreadNative(state.nativeThread)
    let allocator = state.allocator
    Swag.drop(state, 1)
    Memory.free(state, #sizeof(TimerWorker), allocator)
}
