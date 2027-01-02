#global namespace Swag

// The largest number of worker threads the runtime starts.
//
// The bound is a deliberate policy, not a machine limit. A parallel range reserves one runner per
// worker in the frame that dispatches it, so this number is also the stack every parallel section
// touches. A host with more processors than this uses the first sixty-four of them; raising the
// bound means moving that runner storage off the stack first.
const MaxWorkers = 64_u32

// Reads of the ready count an idle worker makes before it parks.
const WorkerSpins = 4096_u32

// The list index of a node that no ready list holds.
const NoReadyShard = Swag.U32.Max

// The number of parked observers a completion can single out.
//
// It must be a power of two, because a node picks its first candidate slot by masking its own address. A
// process with more parked observers than slots keeps the correct but unselective behaviour: completions wake
// every one.
const MaxObservers = 64_u32

// A unit of work the runtime scheduler can run once.
//
// The node is storage the submitter owns and lends to the scheduler: it must stay alive and at
// one address from submission until the work is observed finished. Programs use [[Swag.Task]],
// [[Swag.TaskGroup]], or `parallel for` rather than this node directly.
#[Swag.NoDoc, Swag.DynCast]
struct WorkNode
{
    entry:      maybe func(*WorkNode)     // Runs the work. Set by the owner before submission.
    next:       maybe *WorkNode           // Next node in the scheduler's ready stack.
    previous:   maybe *WorkNode           // Previous ready node; permits a joined target to be removed in constant time.
    state:      AtomicValue!{u32}         // One of the work states below.
    background: bool                      // Waits in the background list and runs below normal priority.
    nested:     bool                      // Part of background work already running, which goes before new background work.
    shard:      u32                       // Ready list holding the node while it is queued as normal work.
}

// The work has never been submitted, or its last run was collected.
internal const WorkStateIdle = 0_u32

// The work is submitted and not started.
internal const WorkStateQueued = 1_u32

// A thread is running the work.
internal const WorkStateRunning = 2_u32

// The work finished. The owner may reuse or destroy the node.
internal const WorkStateDone = 3_u32

// The work is queued on an [[Swag.Executor]], which alone may start it: no join claims it.
internal const WorkStateDedicated = 4_u32

// Returns whether a node in `state` still has work to start or finish.
#[Swag.Inline]
internal func isWorkPending(state: u32)->bool => state == WorkStateQueued or state == WorkStateRunning or state == WorkStateDedicated

// One worker thread and the runtime context it installs.
#[Swag.NoDoc]
struct Worker
{
    scheduler: maybe *Scheduler     // The pool this worker serves.
    handle:    maybe *void          // Host thread handle, owned by the scheduler.
    context:   Context              // This thread's own runtime context.
}

// One list of ready normal work and the lock that guards it.
//
// A worker pushes the work it submits on its own list and takes the newest from it, so a chain of
// small units stays on one thread and one cache. An idle worker takes the oldest unit of another
// list. Each list sits on its own cache lines, so workers that use their own lists do not slow each
// other down.
#[Swag.NoDoc]
struct ReadyShard
{
    mutex:   Mutex
    head:    maybe *WorkNode     // Newest ready node.
    tail:    maybe *WorkNode     // Oldest ready node.
    padding: [64] u8             // Keeps the next list off this one's cache line.
}

// The process-wide pool that runs submitted work.
//
// If runtime code is loaded more than once in a process, publish the pool through a process anchor:
// whichever instance asks first installs it, and every other instance resolves the same one. One
// process therefore has one worker budget.
#[Swag.NoDoc]
struct Scheduler
{
    mutex:             Mutex                    // Guards the background list, the budget and the worker roster.
    ready:             Condition                // Wakes a worker when work is pushed.
    finished:          Condition                // Wakes completion observers and process drains.
    shards:            maybe [*] ReadyShard     // Normal ready work: one list per worker, then one for other threads.
    shardCount:        u32                      // Lists in `shards`: the roster capacity plus one.
    queued:            AtomicValue!{u32}        // Normal nodes in the ready lists.
    sleeping:          AtomicValue!{u32}        // Workers parked, or about to park, on `ready`.
    backgroundQueued:  AtomicValue!{u32}        // Nodes in the background list.
    backgroundHead:    maybe *WorkNode          // Nested background work, newest first, then the other, oldest first.
    backgroundTail:    maybe *WorkNode
    backgroundRunning: u32     // Claimed background nodes, guarded by the mutex.
    backgroundBudget:  BackgroundBudget
    pressureAt:        u64                   // Next host sample in monotonic ticks; guarded by the mutex.
    normalStreak:      AtomicValue!{u32}     // Bound priority preference so admitted background work progresses.
    accepted:          AtomicValue!{u32}     // Submitted and not yet finished.
    joining:           AtomicValue!{u32}     // Registered completion waiters; each registration holds the mutex.
    stopping:          AtomicValue!{u32}     // Set once, at shutdown.
    started:           AtomicValue!{u32}     // Set once the worker roster exists.
    count:             AtomicValue!{u32}     // Published worker count; the roster itself stays under the mutex.
    observed:          [MaxObservers] AtomicValue!{u64}     // The node address each parked observer waits for; zero when the slot is free.
    occupancy:         AtomicValue!{u64}     // One bit per taken slot, so a completion reads one cache line instead of every slot.
    unslotted:         AtomicValue!{u32}     // Parked observers that found no free slot, and therefore still need a broadcast.
    capacity:          u32                   // Worker slots the roster holds.
    requested:         u32                   // Worker count the program asked for, zero for automatic.
    threadLimit:       u32                   // Launch-time ceiling, zero for the normal hardware policy.
    workers:           maybe [*] Worker      // The worker roster, allocated once.
}

// The anchor key of the scheduler inside one process.
private const SchedulerAnchorKey = 1_u32

private var g_Scheduler:      AtomicValue!{u64}
private var g_SchedulerMutex: Mutex
private var g_SchedulerOwned: bool     // Written before publishing the pointer; read at quiescent shutdown.

// Observe an existing roster without creating a scheduler or starting workers.
//
// A concurrent growth can leave this call serial; the next call observes the larger pool. Before startup
// completes, a zero count says nothing about the requested roster.
#[Swag.Inline]
internal func hasSerialWorkerPool()->bool
{
    let known = g_Scheduler.load()
    if known == 0
    {
        return false
    }

    let sched = cast(*Scheduler, known)
    return sched.count.load() < 2 and sched.started.load() != 0
}

// Returns the process scheduler, creating it on first use.
//
// Creating it starts no thread and reserves no execution resource: a program that never submits
// work only pays for one small allocation.
internal func schedulerInstance()->*Scheduler
{
    var known = g_Scheduler.load()
    if known != 0
    {
        return cast(*Scheduler, known)
    }

    // Serialize first use within this artifact, including the host-anchor failure path.
    // Readers acquire the published pointer without locking once initialization is complete.
    g_SchedulerMutex.lock()
    defer g_SchedulerMutex.unlock()
    known = g_Scheduler.load()
    if known != 0
    {
        return cast(*Scheduler, known)
    }

    let created = cast(maybe *Scheduler, __bootstrapAlloc(#sizeof(Scheduler)))
    if not created
    {
        Swag.panic("cannot allocate the runtime scheduler", #curlocation)
    }

    created.backgroundBudget.limit = 1

    let winner = cast(*Scheduler, __hostProcessSingleton(SchedulerAnchorKey, created))
    if winner == created
    {
        g_SchedulerOwned = true
    }
    else
    {
        // Another artifact of this process installed the pool first. Nothing has touched this
        // candidate yet, so releasing it is enough.
        __bootstrapFree(cast(maybe [*] void, created))
    }

    g_Scheduler.store(cast(u64, winner))
    return winner
}

// Starts the process worker pool now, if it is not running yet.
//
// The pool starts on its own at the first submission, so this is only useful to move that cost
// out of the first parallel section -- a program whose first parallel work is also its most
// latency-sensitive can pay for the threads earlier.
public func startWorkers()
{
    discard activeScheduler()
}

// Returns the number of worker threads that run submitted work.
//
// Asking starts the pool, because asking is how a program sizes the partitioning it is about to
// submit. The answer is zero under compile-time execution, where work runs on the submitting
// thread.
//
// `SWAG_RUNTIME_THREADS` limits this count when set before the process starts. The submitting
// thread and dedicated executors are separate from this pool.
//
// Use it to size a partitioning, never to decide whether a submitted unit will complete: a
// submitted unit always completes, on a worker or on the submitting thread.
public func workerCount()->u32
{
    let sched = activeScheduler()
    return sched.count.load()
}

// Sets how many worker threads the process runs.
//
// Zero, the default, lets the runtime choose from the host processor count. Asking for more than
// the pool currently runs starts the missing threads, up to one per host processor; asking for
// fewer never stops a running one. One process has one budget, whichever artifact sets it.
//
// The `SWAG_RUNTIME_THREADS` environment variable caps every request, including zero. It is
// read once when the process pool starts. An unset, empty, or zero value keeps the normal
// hardware policy; otherwise it accepts up to ten decimal digits from 1 through 4294967295.
// Other values stop the program when the pool starts. This ceiling applies to the
// shared task and parallel-range pool, not the submitting thread or dedicated executors.
//
// Compile-time execution runs no worker at all, so the count stays zero there.
public func setWorkerCount(count: u32)
{
    let sched = schedulerInstance()
    sched.mutex.lock()
    defer sched.mutex.unlock()

    sched.requested = count
    if sched.started.load() != 0
    {
        startWorkers(sched, count)
    }
}

// Starts the worker roster once, and returns the scheduler.
private func activeScheduler()->*Scheduler
{
    let sched = schedulerInstance()
    if sched.started.load() != 0
    {
        return sched
    }

    sched.mutex.lock()
    defer sched.mutex.unlock()

    if sched.started.load() != 0
    {
        return sched
    }

    if not Swag.jit()
    {
        sched.threadLimit = __hostRuntimeThreadLimit()
    }

    startWorkers(sched, sched.requested)
    sched.started.store(1)
    return sched
}

// Brings the roster up to `wanted` threads. The caller holds the scheduler mutex.
private func startWorkers(sched: *Scheduler, wanted: u32)
{
    // Compile-time execution runs inside the compiler's own process, which owns the threads it
    // is willing to have. Work stays on the submitting thread there, which is also the
    // one-worker case every parallel construction must already handle.
    if Swag.jit()
    {
        return
    }

    let hardware = __hostProcessorCount()
    let target   = schedulerWorkerTarget(wanted, hardware, sched.threadLimit)
    var count    = sched.count.load()
    if target <= count
    {
        return
    }

    if not sched.workers
    {
        // The roster is allocated once and never moves: a worker's context and its host thread
        // hold its address for the life of the process.
        let capacity = schedulerWorkerTarget(MaxWorkers, hardware, sched.threadLimit)

        let workers = cast(maybe [*] Worker, __bootstrapAlloc(cast(u64, capacity) * #sizeof(Worker)))
        if not workers
        {
            return
        }

        let shards = cast(maybe [*] ReadyShard, __bootstrapAlloc(cast(u64, capacity + 1) * #sizeof(ReadyShard)))
        if not shards
        {
            __bootstrapFree(cast(maybe [*] void, workers))
            return
        }

        Swag.init(shards, capacity + 1)
        sched.shards     = shards
        sched.shardCount = capacity + 1
        sched.workers    = workers
        sched.capacity   = capacity
    }

    while count < Swag.min(target, sched.capacity)
    {
        let worker = ref sched.workers![count]
        worker.scheduler = sched
        prepareWorkerContext(ref worker.context)

        worker.handle = __hostThreadCreate(ref schedulerWorkerEntry, worker)
        if not worker.handle
        {
            break
        }

        discard __hostSetThreadName(worker.handle, "Swag Job")
        count += 1
        sched.count.store(count)
    }
}

// Gives a thread the runtime is about to start a context of its own, copied from this thread's.
//
// The copy keeps the settings but still points at this thread's scratch blocks; resetting it
// lets the new thread own its storage instead of releasing the creator's. The thread serves
// every later task, whatever allocator was active where it started, so it starts from the default
// one.
internal func prepareWorkerContext(context: *Context)
{
    deref context = deref Swag.getContext()
    context.resetThreadState()
    if let allocator = context.defaultAllocator
    {
        context.allocator = allocator
    }
}

// Installs a prepared context on the calling thread and gives its scratch allocators their capacity.
internal func enterWorkerContext(context: *Context)
{
    Swag.setContext(context)
    context.tempAllocator.setCapacity(__buildCfg.tempAllocatorCapacity, __runtimeAllocator())
    context.errorAllocator.setCapacity(__buildCfg.errorAllocatorCapacity, __runtimeAllocator())
}

// Releases what a worker context owns before its thread ends.
internal func leaveWorkerContext(context: *Context)
{
    context.tempAllocator.release()
    __releaseErrContext(context)
    releaseAllocatorThreadCache()
}

// Runs one node and publishes its completion. The executor runs its dedicated nodes here too.
//
// The work starts from the default allocator, on a worker or on a thread that waits: what it keeps cannot depend on the
// block where the thread that runs it stands.
internal func runWork(sched: *Scheduler, node: *WorkNode, accounted: bool)
{
    // The address is kept before the work runs, because the registry below is consulted after
    // this node may already belong to someone else.
    let address    = cast(u64, node)
    let entry      = node.entry
    let background = accounted and node.background
    if entry
    {
        // A thread that helps can hold work of the other priority: each unit runs at its own.
        let context = Swag.getContext()
        let changes = accounted and context.background != background
        let previous = changes ? enterPriority(background) : ThreadPriority{}
        runEntry(entry, node)
        if changes
        {
            leavePriority(previous)
        }

        releaseWorkAllocatorThreadCache()
    }

    if background
    {
        sched.mutex.lock()
        sched.backgroundRunning -= 1
        if sched.backgroundHead
        {
            sched.ready.wake()
        }

        sched.mutex.unlock()
    }

    // Past this store the owner may reuse or destroy the node, so nothing may read it again.
    //
    // It stays sequentially consistent: this store and the observer reads below pair with an
    // observer's registration and its own read of the state. A release store would let both
    // threads read the old value, and a parked observer would miss this completion.
    node.state.store(WorkStateDone)

    let drained = accounted and sched.accepted.sub(1) == 1
    if sched.joining.load() != 0 and hasWorkObserver(sched, address)
    {
        wakeWorkObservers(sched)
        return
    }

    if drained
    {
        sched.finished.wakeAll()
    }
}

// What a thread gets back once the work of another priority ends.
struct ThreadPriority
{
    host:       s32      // Host priority to restore when the work lowered it.
    background: bool     // Whether the thread ran background work.
}

// Gives the calling thread the priority of background or of normal work, and returns what to restore.
internal func enterPriority(background: bool)->ThreadPriority
{
    let context = Swag.getContext()
    var previous: ThreadPriority
    previous.background = context.background
    context.background  = background
    if background
    {
        previous.host = __hostThreadEnterBackground()
    }
    else
    {
        // Zero is the normal priority of every host.
        __hostThreadLeaveBackground(0)
    }

    return previous
}

// Restores the priority that [[enterPriority]] replaced.
internal func leavePriority(previous: ThreadPriority)
{
    let context = Swag.getContext()
    if previous.background and not context.background
    {
        discard __hostThreadEnterBackground()
    }
    else
    {
        __hostThreadLeaveBackground(previous.host)
    }

    context.background = previous.background
}

// Runs the entry of a node with the default allocator, then gives back to the thread the one that it had.
private func runEntry(entry: func(*WorkNode), node: *WorkNode)
{
    let context = Swag.getContext()
    let known   = context.defaultAllocator
    if not known
    {
        // The first allocation of the thread installs it.
        entry(node)
        return
    }

    let previous = context.allocator
    context.allocator = known
    entry(node)
    context.allocator = previous
}

// Whether a parked observer is waiting for this node.
//
// The registry is the scheduler's own storage and holds addresses, never node contents, so it
// stays readable after a completion has released its node. An address that a new node reused
// only produces an extra wake, and every observer rechecks its own state after one.
#[Swag.NoInline]
private func hasWorkObserver(sched: *Scheduler, address: u64)->bool
{
    if sched.unslotted.load() != 0
    {
        return true
    }

    // Walking the taken slots keeps an idle registry to one load, which is what most completions
    // see: a parked observer is rare, and a completion must not pay for the slots nobody uses.
    var taken = sched.occupancy.load()
    while taken != 0
    {
        let index = Swag.trailingZeros(taken)
        if sched.observed[index].load() == address
        {
            return true
        }

        taken &= taken - 1
    }

    return false
}

// Publishes `address` in a free registry slot, and returns the slot that must be released after
// the wait. `MaxObservers` means every slot was taken: that observer is counted separately and
// every completion broadcasts while it waits.
//
// The publication precedes the observer's own state check, and a completion publishes Done before
// reading the registry. One of the two therefore always observes the other.
private func claimObserverSlot(sched: *Scheduler, address: u64)->u32
{
    let first = cast(u32, ((address >> 5) & cast(u64, (MaxObservers - 1))))
    for offset in MaxObservers
    {
        let index = (first + offset) & (MaxObservers - 1)
        if sched.observed[index].load() != 0
        {
            continue
        }

        if sched.observed[index].compareExchange(0, address) == 0
        {
            discard sched.occupancy.bitOr(1_u64 << index)
            return index
        }
    }

    discard sched.unslotted.add(1)
    return MaxObservers
}

private func releaseObserverSlot(sched: *Scheduler, slot: u32)
{
    if slot >= MaxObservers
    {
        discard sched.unslotted.sub(1)
        return
    }

    // The bit goes first: a completion that still sees it reads an address the observer no longer
    // waits for, which costs one extra wake and nothing else.
    discard sched.occupancy.bitAnd(~(1_u64 << slot))
    sched.observed[slot].store(0)
}

// Only registered observers need the completion lock. Registration precedes the observer's
// state check, and Done precedes this registration check: sequential consistency guarantees
// either a wake under the mutex or observation of Done before sleeping. No access to the
// completed node is permitted here; its owner may already have reused or released it.
#[Swag.NoInline]
private func wakeWorkObservers(sched: *Scheduler)
{
    sched.mutex.lock()
    sched.finished.wakeAll()
    sched.mutex.unlock()
}

// Removes one node from the background list. The caller holds the mutex and has checked its
// queued state.
#[Swag.Inline]
private func unlinkBackground(sched: *Scheduler, node: *WorkNode)
{
    if node.previous
    {
        node.previous.next = node.next
    }
    else
    {
        sched.backgroundHead = node.next
    }

    if node.next
    {
        node.next.previous = node.previous
    }
    else
    {
        sched.backgroundTail = node.previous
    }

    node.next     = null
    node.previous = null
    discard sched.backgroundQueued.sub(1)
}

// Removes one node from its ready list. The caller holds the list's lock and has checked its
// queued state.
#[Swag.Inline]
private func unlinkReady(sched: *Scheduler, shard: *ReadyShard, node: *WorkNode)
{
    if node.previous
    {
        node.previous.next = node.next
    }
    else
    {
        shard.head = node.next
    }

    if node.next
    {
        node.next.previous = node.previous
    }
    else
    {
        shard.tail = node.previous
    }

    node.next     = null
    node.previous = null
    discard sched.queued.sub(1)
}

// Pushes `node` as the newest ready node of list `index`.
#[Swag.Inline]
private func pushReady(sched: *Scheduler, index: u32, node: *WorkNode)
{
    let shard = ref sched.shards![index]
    shard.mutex.lock()
    node.shard    = index
    node.previous = null
    node.next     = shard.head
    if shard.head
    {
        shard.head.previous = node
    }
    else
    {
        shard.tail = node
    }

    shard.head = node
    discard sched.queued.add(1)
    shard.mutex.unlock()
}

// Returns the ready list of the calling thread: its own list on a worker, the shared last list
// on any other thread.
private func homeShard(sched: *Scheduler)->u32
{
    // Before the pool starts there is no list at all; `popWork` finds nothing whatever the index.
    let workers = sched.workers
    if not workers
    {
        return 0
    }

    let context = cast(u64, Swag.getContext())
    let first   = cast(u64, ref workers[0].context)
    let stride  = #sizeof(Worker)
    if context >= first
    {
        let index = (context - first) / stride
        if index < sched.capacity and context == first + index * stride
        {
            return cast(u32, index)
        }
    }

    return sched.shardCount - 1
}

// Wakes one parked worker, if any is parked.
//
// A worker counts itself in `sleeping` under the mutex before it checks `queued` and parks, and
// a submission counts in `queued` before it reads `sleeping`: one of the two always sees the
// other, so a pushed node never waits for a worker that missed it. Taking and releasing the
// mutex waits for a worker between its check and its wait; the wake itself is sent after, so the
// woken worker does not block on a mutex this thread still holds.
#[Swag.Inline]
private func wakeWorker(sched: *Scheduler)
{
    if sched.sleeping.load() == 0
    {
        return
    }

    sched.mutex.lock()
    sched.mutex.unlock()
    sched.ready.wake()
}

// A non-helping join makes its dependency urgent without running it on the waiting thread.
// Otherwise a background parent could hold the last admission slot while idle workers cannot
// start its child. The task body still keeps its requested host priority.
#[Swag.NoDoc]
internal func requestWork(node: *WorkNode)
{
    if node.state.load() != WorkStateQueued or not node.background
    {
        return
    }

    let sched = schedulerInstance()
    sched.mutex.lock()
    defer sched.mutex.unlock()
    if node.state.load() != WorkStateQueued or not node.background or not sched.shards
    {
        return
    }

    unlinkBackground(sched, node)
    node.background = false
    pushReady(sched, homeShard(sched), node)
    sched.ready.wake()
}

// Claims the requested ready node, or any ready node when no target was supplied.
//
// Normal work comes from the list `home` first, newest first, then from the other lists, oldest
// first. Each list has its own lock, and a node goes from Queued to Running under the lock of the
// list that holds it, so two threads never claim the same node. Removing a specific target never
// scans unrelated queued work. A targeted join bypasses admission: the caller must be able to run
// its own dependency even while every background slot is held by an ancestor. Its body still
// counts until it returns.
private func popWork(sched: *Scheduler, home: u32, target: maybe *WorkNode = null, takeBackground = true)->maybe *WorkNode
{
    if let node = target
    {
        if node.background
        {
            sched.mutex.lock()
            if node.state.load() == WorkStateQueued and node.background
            {
                unlinkBackground(sched, node)
                sched.backgroundRunning += 1
                sched.normalStreak.store(0)
                node.state.store(WorkStateRunning)
                sched.mutex.unlock()
                return node
            }

            sched.mutex.unlock()
        }

        if node.state.load() != WorkStateQueued or not sched.shards
        {
            return null
        }

        // A queued normal node stays in the list it was pushed on until it is claimed. One on its
        // way to a list names none yet; the caller looks again.
        let index = node.shard
        if index == NoReadyShard
        {
            return null
        }

        let shard = ref sched.shards[index]
        shard.mutex.lock()
        defer shard.mutex.unlock()
        if node.state.load() != WorkStateQueued or node.background
        {
            return null
        }

        unlinkReady(sched, shard, node)
        node.state.store(WorkStateRunning)
        return node
    }

    if takeBackground and sched.backgroundQueued.load() != 0
    {
        if let node = popBackground(sched)
        {
            return node
        }
    }

    if sched.queued.load() == 0 or not sched.shards
    {
        return null
    }

    // The newest node of the home list, then the oldest node of each worker's list.
    for offset in sched.shardCount
    {
        let index = (home + offset) % sched.shardCount
        let shard = ref sched.shards[index]
        if not shard.head
        {
            continue
        }

        shard.mutex.lock()

        // The shared list has no owner, and its submitters join their work oldest first: take
        // its newest node, so they meet the workers only at the end.
        let node = offset == 0 or index == sched.shardCount - 1 ? shard.head : shard.tail
        if not node
        {
            shard.mutex.unlock()
            continue
        }

        unlinkReady(sched, shard, node)
        node.state.store(WorkStateRunning)
        shard.mutex.unlock()

        if sched.normalStreak.load() < 8
        {
            discard sched.normalStreak.add(1)
        }

        return node
    }

    return null
}

// Returns whether one more background unit may start. The caller holds the mutex.
//
// A part of the workers stays free for normal work, which therefore never waits for the end of a long background
// unit. New background work also needs room in the budget, which counts the memory of its whole body. Nested work
// belongs to a body already counted: it only needs a worker.
private func admitsBackground(sched: *Scheduler, node: *const WorkNode)->bool
{
    let workers  = sched.count.load()
    let reserved = Swag.max(workers / 4, 1)
    let room     = workers > reserved ? workers - reserved : 1_u32
    if sched.backgroundRunning >= room
    {
        return false
    }

    return node.nested or sched.backgroundRunning < sched.backgroundBudget.limit
}

// Claims the first background node when the admission budget has room and normal work has had
// its bounded turn.
private func popBackground(sched: *Scheduler)->maybe *WorkNode
{
    sched.mutex.lock()
    defer sched.mutex.unlock()
    if not sched.backgroundHead
    {
        return null
    }

    let now = __hostMonotonicTicks()
    if now >= sched.pressureAt
    {
        let previousLimit = sched.backgroundBudget.limit
        sched.backgroundBudget.update(__hostWorkPressure(), sched.count.load(), sched.backgroundRunning)
        sched.pressureAt = now + __hostMonotonicFrequency() / 4
        if sched.backgroundBudget.limit > previousLimit
        {
            sched.ready.wakeAll()
        }
    }

    let node = sched.backgroundHead
    if not node or node.state.load() != WorkStateQueued or not admitsBackground(sched, node)
    {
        return null
    }

    if sched.queued.load() != 0 and sched.normalStreak.load() < 8
    {
        return null
    }

    unlinkBackground(sched, node)
    sched.backgroundRunning += 1
    sched.normalStreak.store(0)
    node.state.store(WorkStateRunning)
    return node
}

// Runs one ready node if there is one, and returns whether it ran anything.
//
// A thread outside the pool that waits for normal work leaves background work to the workers: one long unit would
// hold it well past what it waits for. A worker takes both, since a pool whose every thread waits must still advance.
internal func runPendingWork()->bool
{
    let sched = schedulerInstance()
    let home  = homeShard(sched)
    let helps = home + 1 < sched.shardCount or Swag.getContext().background
    let node  = popWork(sched, home, takeBackground: helps)
    if not node
    {
        return false
    }

    runWork(sched, node, true)
    return true
}

#[Swag.CallingConvention(.C)]
private func schedulerWorkerEntry(param: maybe *void)->u32
{
    __hostEnterFaultStack()
    let worker = cast(*Worker, unwrap param)
    let sched  = unwrap worker.scheduler
    let home   = homeShardOf(sched, worker)

    enterWorkerContext(ref worker.context)

    // The allocator may belong to another artifact, whose thread storage this code cannot read: only the
    // interface reaches the memory this thread keeps.
    let allocator = __runtimeAllocator()
    for
    {
        let node = popWork(sched, home)
        if node
        {
            runWork(sched, node, true)
            continue
        }

        // Work often follows work: a submission or a released successor usually arrives within
        // a few microseconds, and parking and being woken costs two system calls. Watch the
        // ready count for a moment first.
        var spins = 0_u32
        while spins < WorkerSpins and
              sched.queued.loadRelaxed() == 0 and
              sched.stopping.loadRelaxed() == 0
        {
            spins += 1
        }

        if spins < WorkerSpins and sched.stopping.loadRelaxed() == 0
        {
            continue
        }

        // Once a worker keeps no memory, it can sleep for good.
        let rested = allocator.restThread(false)
        sched.mutex.lock()
        if sched.stopping.load() != 0
        {
            sched.mutex.unlock()
            break
        }

        var expired: bool
        discard sched.sleeping.add(1)
        if sched.queued.load() == 0
        {
            // A full background budget parks workers too. A timeout resamples pressure even
            // when no task finishes; submission and completion still wake them immediately.
            if sched.backgroundHead
            {
                if not admitsBackground(sched, sched.backgroundHead)
                {
                    discard sched.ready.waitFor(ref sched.mutex, 250)
                }
            }
            else if rested
            {
                sched.ready.wait(ref sched.mutex)
            }
            else
            {
                expired = not sched.ready.waitFor(ref sched.mutex, cast(u32, AllocatorPurgeDelayMs))
            }
        }

        discard sched.sleeping.sub(1)
        sched.mutex.unlock()

        // Between two frames or two parallel loops a worker keeps what it freed. Without work for the
        // whole purge delay, only it can give that memory back, and it is about to sleep for long.
        if expired and sched.queued.load() == 0
        {
            discard allocator.restThread(true)
        }
    }

    leaveWorkerContext(ref worker.context)
    __hostLeaveFaultStack()
    return 0
}

// Returns the ready list owned by `worker`.
private func homeShardOf(sched: *Scheduler, worker: *Worker)->u32
{
    let first = cast(u64, ref sched.workers![0])
    return cast(u32, (cast(u64, worker) - first) / #sizeof(Worker))
}

// Submits `node` for one execution.
//
// The node and everything its entry reads must stay alive until the work is observed finished.
// With no worker thread the work runs here, so a submitted unit always completes.
//
// Work submitted by background work is background work too, whether it asks for it or not: otherwise one
// background body would spread over the whole pool at normal priority.
internal func submitWork(node: *WorkNode, asked = false)
{
    let sched      = activeScheduler()
    let background = asked or Swag.getContext().background
    node.nested     = background and not asked
    node.next       = null
    node.previous   = null
    node.background = background

    // A join that finds the node queued before a list holds it must not search the list of an
    // earlier submission.
    node.shard = NoReadyShard
    node.state.store(WorkStateQueued)

    if sched.count.load() == 0
    {
        node.state.store(WorkStateRunning)
        runWork(sched, node, false)
        return
    }

    sched.accepted.add(1)

    if not background
    {
        pushReady(sched, homeShard(sched), node)
        wakeWorker(sched)
        return
    }

    sched.mutex.lock()
    if node.nested
    {
        // What is already running ends before new work starts, which also gives its memory back sooner.
        node.next = sched.backgroundHead
        if sched.backgroundHead
        {
            sched.backgroundHead.previous = node
        }
        else
        {
            sched.backgroundTail = node
        }

        sched.backgroundHead = node
    }
    else
    {
        node.previous = sched.backgroundTail
        if sched.backgroundTail
        {
            sched.backgroundTail.next = node
        }
        else
        {
            sched.backgroundHead = node
        }

        sched.backgroundTail = node
    }

    discard sched.backgroundQueued.add(1)
    sched.ready.wake()
    sched.mutex.unlock()
}

// Runs `node` if it is still queued, or waits for the thread that already claimed it.
//
// Helping stays on this join's dependency path. Running an unrelated queue entry here could
// reenter code that needs a lock held by the caller. Descendant-only joins still progress when
// every worker is busy: each joining thread can claim the specific child it needs.
internal func waitWork(node: *WorkNode)
{
    var spins = 0_u32
    for
    {
        let state = node.state.load()
        if not isWorkPending(state)
        {
            break
        }

        if state == WorkStateQueued
        {
            let sched   = schedulerInstance()
            let claimed = popWork(sched, homeShard(sched), node)
            if claimed
            {
                runWork(sched, claimed, true)
                return
            }
        }

        spins += 1
        if spins >= 256
        {
            discard parkWorkObserver(node, cancellable: false)
            return
        }
    }
}

// Waits like `waitWork`, but returns false as soon as the work running on this thread is asked
// to stop, and true once `node` has finished.
//
// It never runs `node` itself: a thread running the work it waits for could not notice the request
// until that work ends. A worker runs it instead; with no worker, it already ran when submitted.
internal func waitWorkUnlessCancelled(node: *WorkNode)->bool
{
    requestWork(node)
    var spins = 0_u32
    for
    {
        let state = node.state.load()
        if not isWorkPending(state)
        {
            return true
        }

        if isCancelled()
        {
            return false
        }

        spins += 1
        if spins >= 256
        {
            return parkWorkObserver(node, cancellable: true)
        }
    }
}

// Parks until `check` answers true, which is how a thread waits on several nodes at once.
//
// While it waits, every completion and every cancellation request wakes it to ask again, so
// `check` must only read state those publish. The caller counts as an observer without a slot
// before asking, and a completion publishes Done before reading that count: one of the two always
// sees the other. It never runs the nodes itself.
internal func waitWorkChange(check: func||()->bool)
{
    if check()
    {
        return
    }

    let sched = schedulerInstance()
    discard sched.unslotted.add(1)
    sched.mutex.lock()
    sched.joining.add(1)
    defer
    {
        sched.joining.sub(1)
        sched.mutex.unlock()
        discard sched.unslotted.sub(1)
    }

    while not check()
    {
        sched.finished.wait(ref sched.mutex)
    }
}

// Wakes the parked observers so a cancellable one can notice that its work was asked to stop.
//
// A request names no node, and requests are rare, so every parked observer wakes and rechecks.
// The request is raised before this reads the parked count, and an observer counts itself before
// reading the request, so one of the two always sees the other.
internal func wakeCancelledObservers()
{
    let known = g_Scheduler.load()
    if known == 0
    {
        return
    }

    let sched = cast(*Scheduler, known)
    if sched.joining.load() != 0
    {
        wakeWorkObservers(sched)
    }
}

// Queued descendants are claimed above before parking is considered. A long-running child
// therefore does not burn its observer's CPU, while short joins retain the lock-free poll.
// Returns whether `node` finished; a `cancellable` observer also returns, with false, once the
// work running on this thread is asked to stop.
#[Swag.NoInline]
private func parkWorkObserver(node: *WorkNode, cancellable: bool)->bool
{
    let sched = schedulerInstance()
    let slot  = claimObserverSlot(sched, cast(u64, node))

    sched.mutex.lock()
    sched.joining.add(1)
    defer
    {
        sched.joining.sub(1)
        sched.mutex.unlock()
        releaseObserverSlot(sched, slot)
    }

    for
    {
        let state = node.state.load()
        if not isWorkPending(state)
        {
            return true
        }

        if cancellable and isCancelled()
        {
            return false
        }

        sched.finished.wait(ref sched.mutex)
    }
}

// Runs ready work of the process until `done` answers true.
//
// The calling thread works instead of sleeping while it waits, which is how a thread waiting for a
// graph of many small units helps the pool finish it. It takes any ready unit, not only the ones
// `done` depends on, so it must not hold a lock such a unit may need. A thread outside the pool leaves
// background units to the workers, unless it runs background work itself. When nothing is ready it
// parks until a unit finishes. `done` must only read state that finishing work publishes.
public func helpUntil(done: func||()->bool)
{
    for
    {
        if done()
        {
            return
        }

        if runPendingWork()
        {
            continue
        }

        // Counting as an observer without a slot makes every completion wake this thread.
        let sched = schedulerInstance()
        discard sched.unslotted.add(1)
        sched.mutex.lock()
        sched.joining.add(1)
        if not done() and sched.queued.load() == 0
        {
            discard sched.finished.waitFor(ref sched.mutex, 1)
        }

        sched.joining.sub(1)
        sched.mutex.unlock()
        discard sched.unslotted.sub(1)
    }
}

// Parks the caller until the work it observes has finished.
//
// The caller executes no queued work. Use this on an external thread when
// the relevant jobs can finish on their workers. The predicate only reads
// state published by those jobs and can run under the scheduler lock.
public func waitUntilWork(done: func||()->bool)->void => waitWorkChange(done)

// Runs ready work until every unit submitted to the process has finished.
//
// This is a shutdown and test convenience over the whole process, not a structured join: it
// cannot tell one owner's work from another's. Prefer waiting on the [[Swag.Task]] or
// [[Swag.TaskGroup]] that owns the work.
public func drainWork()
{
    let sched = schedulerInstance()
    while sched.accepted.load() != 0
    {
        if runPendingWork()
        {
            continue
        }

        sched.mutex.lock()
        if sched.accepted.load() != 0
        {
            discard sched.finished.waitFor(ref sched.mutex, 1)
        }

        sched.mutex.unlock()
    }
}

// Stops the worker threads of the artifact that installed the pool.
internal func __shutdownScheduler()
{
    let sched = g_Scheduler.load()
    if sched == 0 or not g_SchedulerOwned
    {
        return
    }

    drainWork()

    let pool = cast(*Scheduler, sched)
    pool.mutex.lock()
    pool.stopping.store(1)
    pool.mutex.unlock()
    pool.ready.wakeAll()

    for index in pool.count.load()
    {
        __hostThreadJoin(pool.workers![index].handle)
    }

    pool.count.store(0)
    g_Scheduler.store(0)
}
