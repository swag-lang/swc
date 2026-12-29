#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global namespace Threading

using Core.Errors, Math, Time

private func sleepUntil(deadline: *const Linux.timespec)->s32
    where never locks
{
    #[Swag.Trusted("The system only reads the deadline")]
    {
        return Linux.clock_nanosleep(Linux.CLOCK_MONOTONIC, Linux.TIMER_ABSTIME, deadline, null)
    }
}

internal func sleepNative(milliseconds: u32)
    where never locks
{
    let deadline = Time.monotonicDeadline(milliseconds)

    // Retrying the same absolute deadline avoids drift when signals interrupt the wait.
    for
    {
        let error = sleepUntil(ref deadline)
        if error == 0
        {
            return
        }

        if error != Linux.EINTR
        {
            Swag.panic("cannot sleep the current thread", #curlocation)
        }
    }
}

internal func yieldNative()
{
    #[Swag.Trusted("The call takes nothing")]
    {
        if Linux.sched_yield() != 0
        {
            Swag.panic("cannot yield the current thread", #curlocation)
        }
    }
}

internal const MaxThreadWaitCount = 64_u32

internal alias NativeThread = maybe *ThreadState

// What a thread shares with its owner, which deletes it once the thread was joined.
internal struct ThreadState
{
    thread:    Linux.pthread_t
    allocator: maybe Swag.IAllocator

    #[Swag.View]
    late published: *Thread
    mutex:          Swag.Mutex
    changed:        Swag.Condition
    id:             s32
    normalNice:     s32
    finished:       bool
    started:        bool
    joined:         bool
}

// Says who runs, then waits for the start.
private func enterThread(state: *ThreadState)
{
    Sync.scopedLock(ref state.mutex)
    #[Swag.Trusted("The call only gives a number")]
    {
        state.id = Linux.gettid()
    }

    state.changed.wakeAll()
    while not state.started
    {
        #[Swag.Trusted("The owner starts each thread that it made, since it cannot release it before its end")]
        {
            state.changed.wait(ref state.mutex)
        }
    }
}

#[Swag.CallingConvention(.C)]
private func threadEntry(param: maybe *void)->maybe *void
{
    #[Swag.Trusted("'createSuspendedNative' gives this state, and its owner deletes it after the end of this thread")]
    {
        let state = cast(*ThreadState, unwrap param)
        enterThread(state)
        runThread(state.published)

        // Retire the kernel identity before pthread exit can make it available to another thread.
        Sync.scopedLock(ref state.mutex)
        state.finished = true
        state.changed.wakeAll()
    }

    return null
}

private func nicenessOfThisThread()->s32 fail
{
    #[Swag.Trusted("The calls only take numbers")]
    {
        Linux.errno(0)
        let nice    = Linux.getpriority(Linux.PRIO_PROCESS, 0)
        let queried = Linux.errno()
        if queried != 0
        {
            try Errors.failLinuxError(queried)
        }

        return nice
    }
}

internal func createSuspendedNative(published: *Thread, id: *u64)->*ThreadState fail
    where result keeps published
{
    let normalNice = try nicenessOfThisThread()

    // The thread can last longer than the allocator of the block that starts it.
    let context   = Swag.getContext()
    let allocator = context.defaultAllocator orelse context.allocator
    let state     = Memory.new!{ThreadState}(allocator)
    defer #fail Memory.delete(state, allocator)
    state.allocator  = allocator
    state.normalNice = normalNice
    state.published  = published
    #[Swag.Trusted("The entry receives the type that it reads, and the state lives until the thread was joined")]
    {
        let error = Linux.pthread_create(ref state.thread, null, ref threadEntry, state)
        if error != 0
        {
            try Errors.failLinuxError(error)
        }
    }

    // Publish the kernel identity before init returns, but keep the user's body gated.
    Sync.scopedLock(ref state.mutex)
    while state.id == 0
    {
        #[Swag.Trusted("The new thread writes its number first, and waits for nothing before")]
        {
            state.changed.wait(ref state.mutex)
        }
    }

    deref id = cast(u64, state.id)
    return state
}

internal func startNative(state: *ThreadState) fail
{
    Sync.scopedLock(ref state.mutex)
    if state.started
    {
        try Errors.failLinuxError(Linux.EINVAL)
    }

    state.started = true
    state.changed.wake()
}

private func schedulingPolicy(state: *ThreadState)->s32 fail
{
    #[Swag.Trusted("The thread was not joined, and the system writes both values")]
    {
        var policy:    s32
        var parameter: Linux.sched_param
        let error = Linux.pthread_getschedparam(state.thread, ref policy, ref parameter)
        if error != 0
        {
            try Errors.failLinuxError(error)
        }

        return policy
    }
}

// Joins the thread, and gives the native result.
private func joinNative(state: *ThreadState)->s32
{
    #[Swag.Trusted("'createSuspendedNative' made the thread, and 'joined' says that nobody joined it yet")]
    {
        Swag.assert(not state.joined)
        return Linux.pthread_join(state.thread, null)
    }
}

internal func setPriorityNative(state: *ThreadState, priority: ThreadPriority) fail
{
    Sync.scopedLock(ref state.mutex)
    if state.joined or state.finished
    {
        try Errors.failLinuxError(Linux.ESRCH)
    }

    // Nice levels apply to the ordinary scheduler; do not silently replace a real-time policy.
    if (try schedulingPolicy(state)) != Linux.SCHED_OTHER
    {
        try Errors.failLinuxError(Linux.ENOTSUP)
    }

    var offset: s32
    switch #complete priority
    {
    case .Lowest:      offset = 2
    case .BelowNormal: offset = 1
    case .Normal:      offset = 0
    case .AboveNormal: offset = -1
    case .Highest:     offset = -2
    }

    let nice = Math.clamp(state.normalNice + offset, -20, 19)
    #[Swag.Trusted("The calls only take numbers")]
    {
        if Linux.setpriority(Linux.PRIO_PROCESS, cast(u32, state.id), nice) != 0
        {
            try Errors.failLinuxError(Linux.errno())
        }
    }
}

internal func waitOneNative(state: *ThreadState)
    where waits
{
    if state.joined
    {
        return
    }

    let error = joinNative(state)
    if error != 0
    {
        Swag.panic("cannot join the thread", #curlocation)
    }

    state.joined = true
}

// Waits for the body of the thread up to `milliseconds`, and returns whether it ended.
private func waitForEnd(state: *ThreadState, milliseconds: u64)->bool
    where waits
{
    var stopwatch: Time.Stopwatch
    stopwatch.start()
    Sync.scopedLock(ref state.mutex)
    while not state.finished
    {
        let elapsed = stopwatch.elapsedMilliseconds()
        if elapsed >= milliseconds
        {
            return false
        }

        let remaining = milliseconds - elapsed
        let chunk     = Math.min(remaining, cast(u64, Swag.U32.Max - 1))
        discard state.changed.waitFor(ref state.mutex, cast(u32, chunk))
    }

    return true
}

internal func waitForNative(state: *ThreadState, milliseconds: u64)->bool fail
    where waits
{
    if state.joined
    {
        return true
    }

    if milliseconds == 0
    {
        return isDoneNative(state)
    }

    if not waitForEnd(state, milliseconds)
    {
        return false
    }

    let error = joinNative(state)
    if error != 0
    {
        try Errors.failLinuxError(error)
    }

    state.joined = true
    return true
}

internal func waitManyNative(handles: [..] const NativeThread)
    where waits
{
    for handle in handles
    {
        waitOneNative(unwrap handle)
    }
}

// Joins the thread when it has ended, and gives the native result.
private func tryJoinNative(state: *ThreadState)->s32
{
    #[Swag.Trusted("'createSuspendedNative' made the thread, and 'joined' says that nobody joined it yet")]
    {
        Swag.assert(not state.joined)
        return Linux.pthread_tryjoin_np(state.thread, null)
    }
}

internal func isDoneNative(state: *ThreadState)->bool
{
    if state.joined
    {
        return true
    }

    let error = tryJoinNative(state)
    if error == Linux.EBUSY
    {
        return false
    }

    if error != 0
    {
        Swag.panic("cannot query the thread's completion", #curlocation)
    }

    state.joined = true
    return true
}

// Releases the state of a thread that was joined.
private func deleteState(state: *ThreadState)
{
    Memory.delete(state, #copy state.allocator)
}

internal func closeNative(state: *ThreadState)
    where ends state
{
    Swag.assert(state.joined)
    deleteState(state)
}
