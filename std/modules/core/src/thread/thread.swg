#global public
#global namespace Threading
#global #[Swag.StrictSafety]

using Core.Errors, Swag, Math, Time

// Selects the scheduling priority of a thread.
//
// On Linux, these are per-thread nice levels under POSIX `SCHED_OTHER`, relative to the
// creator's nice value sampled during initialization: Lowest adds 2, BelowNormal adds 1,
// Normal adds 0, AboveNormal subtracts 1, and Highest subtracts 2, clamped to -20 through 19.
// Raising priority, including returning to Normal after lowering it, can fail without the
// required host permission or resource limit. Other scheduling policies are not changed.
enum ThreadPriority
{
    Lowest          // Two steps below normal
    BelowNormal     // One step below normal
    Normal          // Default priority
    AboveNormal     // One step above normal
    Highest         // Two steps above normal
}

// Owns an operating-system thread with inherited context settings and independent scratch storage.
//
// [[Core.Threading.Thread.init]] creates the thread suspended and [[Core.Threading.Thread.start]]
// runs it once. A repeated start fails. Calls that change the same thread, query its native
// handle or ask it to stop must be serialized by the owner. The body can read its published context, user data and
// cooperative stop flag.
// The value must be waited for, with [[Core.Threading.Thread.wait]],
// [[Core.Threading.Thread.waitFor]], or [[Core.Threading.wait]], before it is dropped. It can
// move while the thread runs, since the body receives a value of its own. Start the thread
// before waiting for it to finish.
#[Swag.NoCopy]
struct Thread
{
    public
    {
        userLambda: maybe func||(*const Thread)     // Body the thread runs; it receives the published value of the thread.

        context:   Swag.Context     // Inherited settings with thread-owned temporary and error storage.
        userParam: maybe *void      // Caller data the body can read back.

        priority = ThreadPriority.Normal     // Current scheduling priority.

        // Cooperative stop flag, raised by [[Core.Threading.Thread.safeForceEnd]]; the body polls it with
        // [[Swag.AtomicFlag.isRaised]].
        readonly requestEnd: Swag.AtomicFlag

        // Identity of the running thread, established when it starts.
        readonly id: u64
    }

    // What the running thread reads: a copy of the public fields, that the start makes.
    #[Swag.Owns]
    published: maybe *Thread

    allocator: maybe Swag.IAllocator     // Where `published` comes from.

    // Platform handle of the thread, owned by this value.
    #[Swag.Owns]
    handle:  NativeThread
    started: bool
}

// Takes the settings of the calling thread, but not its live scratch blocks, its errors, nor the allocator of the block
// that creates the new thread, which can last longer than this block.
private func inheritContext(context: *Swag.Context)
{
    deref context = deref Swag.getContext()
    context.resetThreadState()
    if let known = context.defaultAllocator
    {
        context.allocator = known
    }
}

// Copies the settings that the owner of a thread can change before its start.
private func shareSettings(context: *Swag.Context, settings: *const Swag.Context)
    where context keeps settings.allocator
    where context keeps settings.defaultAllocator
{
    context.allocator        = settings.allocator
    context.defaultAllocator = settings.defaultAllocator
    context.runtimeFlags     = settings.runtimeFlags
    context.user0            = settings.user0
    context.user1            = settings.user1
    context.user2            = settings.user2
    context.user3            = settings.user3
    context.panic            = settings.panic
    if let allocator = settings.tempAllocator.allocator
    {
        context.tempAllocator.setCapacity(settings.tempAllocator.capacity, allocator)
    }
}

// Releases what a thread read, once it has ended.
private func deletePublished(published: *Thread, allocator: maybe Swag.IAllocator)
{
    Memory.delete(published, allocator)
}

impl Thread
{
    // Asserts that the thread was waited for before its owner goes away.
    mtd opDrop()
    {
        Swag.assert(not .isValid(), "thread is not terminated")
    }

    // Returns whether this value owns a thread, from [[Core.Threading.Thread.init]] until it is waited for.
    mtd const isValid()->bool => .handle != null

    // Asks the thread to stop by raising `requestEnd`, which its body must poll.
    mtd safeForceEnd()
    {
        .requestEnd.raise()
        if let published = .published
        {
            published.requestEnd.raise()
        }
    }

    // Suspends the current thread for at least `duration`.
    func sleep(duration: Time.Duration)
        where never locks
    {
        var remaining = duration.millisecondsCeiling()
        while remaining > Swag.U32.Max - 1
        {
            sleepNative(Swag.U32.Max - 1)
            remaining -= Swag.U32.Max - 1
        }

        sleepNative(cast(u32, remaining))
    }

    // Yields the remainder of the current thread's time slice.
    func yield()
    {
        yieldNative()
    }

    // Creates a suspended thread that runs `lambda` with the calling thread's context settings.
    //
    // The thread starts from the default allocator, whatever allocator is installed where it is created. A body that needs
    // another one installs it with [[Core.Memory.withAllocator]].
    //
    // `tempAllocSize` sets the capacity of the thread's temporary allocator in bytes; zero
    // leaves it without capacity. Error storage and propagation state are never shared with the
    // creating thread. The body receives a value that the start fills from this one: it reads `userParam` through
    // it and polls `requestEnd` to stop when [[Core.Threading.Thread.safeForceEnd]] asks. Call
    // [[Core.Threading.Thread.start]] to run the thread. On failure, the body never runs and
    // the value owns no thread; it can be initialized again.
    mtd init(lambda: func||(*const Thread), userParam: maybe *void = null, priority = ThreadPriority.Normal, tempAllocSize: s32 = -1) fail
        where waits
        where .userLambda keeps lambda
        where .userParam keeps userParam
        where ends .handle
        where ends .published
    {
        Swag.assert(not .isValid(), "thread already created")
        .started = false

        let inheritedCapacity = Swag.getContext().tempAllocator.capacity
        inheritContext(ref .context)

        var initialized = false
        defer if not initialized
        {
            if .handle
            {
                // The suspended native thread owns the context only after it starts. Run an
                // empty body so its usual teardown releases all per-thread state, then join it.
                expect startNative(.handle)
                .wait()
            }
            else
            {
                .context.tempAllocator.release()
                .releasePublished()
            }

            .id = 0
        }

        let allocator = unwrap .context.allocator
        if tempAllocSize < 0
        {
            .context.tempAllocator.setCapacity(inheritedCapacity, allocator)
        }
        else if tempAllocSize != 0
        {
            .context.tempAllocator.setCapacity(cast(u64, tempAllocSize), allocator)
        }

        // The thread can last longer than the allocator of the block that creates it.
        let published = Memory.new!{Thread}(allocator)
        inheritContext(ref published.context)
        .allocator  = allocator
        .published  = published
        .handle     = try createSuspendedNative(published, ref .id)
        .userLambda = lambda
        .userParam  = userParam
        .requestEnd.reset()
        try .setPriority(priority)
        initialized = true
    }

    // Starts this suspended thread. A repeated call fails with BadParameterError.
    mtd start() fail
        where .published keeps .context.allocator
        where .published keeps .context.defaultAllocator
    {
        Swag.assert(.isValid())
        if .started
        {
            fail BadParameterError{"thread already started"}
        }

        // The thread reads its value only once it runs.
        let published = unwrap .published
        published.userLambda = .userLambda
        shareSettings(ref published.context, ref .context)
        published.userParam = .userParam
        published.priority  = .priority
        published.id        = .id
        if .requestEnd.isRaised()
        {
            published.requestEnd.raise()
        }

        try startNative(unwrap .handle)
        .started = true
    }

    // Changes this thread's scheduling priority.
    //
    // On Linux, only this thread's nice value changes; the caller and sibling threads keep
    // theirs. An exited thread or a denied change fails without updating `priority`.
    mtd setPriority(priority: ThreadPriority) fail
    {
        Swag.assert(.isValid())
        try setPriorityNative(unwrap .handle, priority)
        .priority = priority
    }

    // Waits for this started thread to finish and releases its handle.
    mtd wait()
        where waits
        where ends .handle
        where ends .published
    {
        Swag.assert(.isValid())
        waitOneNative(unwrap .handle)
        .close()
    }

    // Releases what the thread used, once it has ended.
    internal mtd close()
        where ends .handle
        where ends .published
    {
        #[Swag.Trusted("The public fields show nothing of what the thread read, which was filled from them")]
        {
            closeNative(unwrap .handle)
        }

        .handle = null
        .releasePublished()
    }

    private mtd releasePublished()
        where ends .published
    {
        if .published
        {
            #[Swag.Trusted("The public fields show nothing of what the thread read, which was filled from them")]
            {
                deletePublished(.published, .allocator)
            }

            .published = null
        }
    }

    // Waits up to `timeout` for this thread to finish and returns whether it did.
    //
    // The timeout must be finite, nonnegative, and representable as a u64 millisecond count. A
    // timeout leaves the thread running or joinable and retains its handle; success releases the
    // handle just like [[Core.Threading.Thread.wait]]. The wait uses a monotonic clock.
    mtd waitFor(timeout: Time.Duration)->bool fail
        where waits
        where ends .handle
        where ends .published
    {
        Swag.assert(.isValid())
        if not timeout.isValidTimeout()
        {
            fail BadParameterError{"thread timeout is outside the supported range"}
        }

        let milliseconds = timeout.millisecondsCeiling()
        if not (try waitForNative(unwrap .handle, milliseconds))
        {
            return false
        }

        .close()
        return true
    }

    // Returns whether this thread has finished without blocking.
    mtd isDone()->bool
    {
        Swag.assert(.isValid())
        return isDoneNative(unwrap .handle)
    }
}

// Lets the program say why the calling thread ends it, from the start of the thread to its end. The release that builds
// this module can have a runtime without these functions.
internal func enterFaultStack()
{
    #static if #defined(Swag.enterFaultStack)
    {
        Swag.enterFaultStack()
    }
}

internal func leaveFaultStack()
{
    #static if #defined(Swag.leaveFaultStack)
    {
        Swag.leaveFaultStack()
    }
}

// Runs the body of a thread, on this thread.
internal func runThread(thread: *Thread)
{
    enterFaultStack()
    #[Swag.Trusted("The owner releases this value once the thread has ended")]
    {
        Swag.setContext(thread.context)
    }

    let lambda = thread.userLambda
    if lambda
    {
        lambda(thread)
    }

    thread.context.tempAllocator.release()
    thread.context.releaseErrorStorage()
    Swag.releaseAllocatorThreadCache()
    leaveFaultStack()
}

// Waits for every thread and releases all their native handles.
func wait(threads: *Thread...)
    where waits
    where ends any Thread.handle
    where ends any Thread.published
{
    var handles: [MaxThreadWaitCount] NativeThread
    var start = 0_u64
    while start < threads.count
    {
        let count = Math.min(MaxThreadWaitCount, cast(u32, (threads.count - start)))
        for i in count
        {
            let thread = threads[start + cast(u64, i)]
            Swag.assert(thread.isValid())
            handles[i] = thread.handle
        }

        waitManyNative(handles[until count])
        start += count
    }

    #[Swag.Trusted("The threads are values of the caller, and what each of them releases belongs to it alone")]
    {
        for thread in threads
        {
            thread.close()
        }
    }
}
