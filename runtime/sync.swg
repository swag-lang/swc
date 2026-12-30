#global namespace Swag

// Waits without a deadline.
const InfiniteWait = 0xFFFF_FFFF_u32

// Mutual exclusion over the state a program keeps beside it.
//
// A zero-initialized value is a free lock, so a `Mutex` needs no construction and can be a
// global. The lock is neither recursive nor fair: a thread that locks twice deadlocks, and a
// waiter has no ordering guarantee. The value must stay at one address while another thread can
// reach it, so it must not be copied or moved once anything can lock it.
struct Mutex
{
    // Host lock storage. Never read or written by user code.
    storage: maybe *void
}

impl Mutex
{
    // Acquires the lock, waiting until no other thread holds it.
    mtd lock() => __hostLockExclusive(ref .storage)

    // Releases the lock. Only the thread that acquired it may release it.
    mtd unlock() => __hostUnlockExclusive(ref .storage)

    // Acquires the lock only if it is free, and returns whether it did.
    mtd tryLock()->bool => __hostTryLockExclusive(ref .storage)

    // Waits until `condition` is true, for `milliseconds` at most. Returns whether it is.
    // [[Swag.InfiniteWait]] waits without a deadline.
    //
    // The caller holds the lock. `condition` runs with it, and only reads what the lock guards. The lock is free during the
    // wait, so that another thread can change this, and the caller holds it again after, whatever the result.
    //
    // Nothing wakes the caller: it looks again, after 8 milliseconds at most. For a wait that ends as soon as the change
    // comes, use a [[Swag.Condition]], that each change has to wake.
    //
    // ```swag
    // Swag.scopedLock(ref queue.lock)
    // if queue.lock.waitUntil(func|queue|()->bool => queue.items.count != 0, 100)
    // {
    //     take(ref queue.items)
    // }
    // ```
    mtd waitUntil(condition: func||()->bool, milliseconds: u32)->bool
    {
        // Nobody wakes it: the change comes under the lock alone.
        const LongestPause = 8_u32
        var never: Condition
        var longest   = 1_u32
        let frequency = __hostMonotonicFrequency()
        let start     = __hostMonotonicTicks()
        let limit     = cast(u64, milliseconds) * frequency / 1_000
        while not condition()
        {
            var pause = longest
            if milliseconds != InfiniteWait
            {
                let spent = __hostMonotonicTicks() - start
                if spent >= limit
                {
                    return false
                }

                let rest = (limit - spent) * 1_000 / frequency + 1
                pause = cast(u32, Swag.min(cast(u64, longest), rest))
            }

            discard never.waitFor(me, pause)
            longest = Swag.min(longest * 2, LongestPause)
        }

        return true
    }
}

// A lock that admits either one writer or any number of concurrent readers.
//
// A zero-initialized value is a free lock. Readers and writers use different release operations,
// and a reader cannot upgrade to a writer while holding the shared side: release first, then
// acquire exclusively and revalidate whatever the read observed.
struct RWLock
{
    // Host lock storage. Never read or written by user code.
    storage: maybe *void
}

impl RWLock
{
    // Acquires exclusive access, waiting until no reader or writer holds the lock.
    mtd lock() => __hostLockExclusive(ref .storage)

    // Releases exclusive access.
    mtd unlock() => __hostUnlockExclusive(ref .storage)

    // Acquires exclusive access only if the lock is free, and returns whether it did.
    mtd tryLock()->bool => __hostTryLockExclusive(ref .storage)

    // Acquires shared access, waiting until no writer holds the lock.
    mtd lockShared() => __hostLockShared(ref .storage)

    // Releases shared access.
    mtd unlockShared() => __hostUnlockShared(ref .storage)

    // Acquires shared access only if no writer holds the lock, and returns whether it did.
    mtd tryLockShared()->bool => __hostTryLockShared(ref .storage)
}

// A wait queue attached to a [[Swag.Mutex]], for state one thread publishes and another awaits.
//
// A zero-initialized value is an empty queue. [[Swag.Condition.wait]] releases the mutex, waits,
// and reacquires it, so a wake can be lost between the two: always wait in a loop that rechecks
// the predicate the state actually encodes.
//
// ```swag
// mutex.lock()
// defer mutex.unlock()
// while not ready
// {
//     condition.wait(ref mutex)
// }
// ```
struct Condition
{
    // Host condition storage. Never read or written by user code.
    storage: maybe *void
}

impl Condition
{
    // Releases `mutex`, waits for a wake, then reacquires `mutex` before returning.
    //
    // A waiting thread does not run ready work, so the wake must come from something that is
    // already running rather than from work still queued behind this wait.
    mtd wait(mutex: *Mutex) { discard __hostConditionWait(ref .storage, ref mutex.storage, InfiniteWait) }

    // Waits like [[Swag.Condition.wait]] but gives up after `milliseconds`.
    //
    // Returns `false` when the deadline expired rather than a wake arriving. `mutex` is
    // reacquired either way.
    mtd waitFor(mutex: *Mutex, milliseconds: u32)->bool => __hostConditionWait(ref .storage, ref mutex.storage, milliseconds)

    // Wakes one waiter, if any is waiting.
    mtd wake() => __hostConditionWake(ref .storage)

    // Wakes every current waiter.
    mtd wakeAll() => __hostConditionWakeAll(ref .storage)
}

// A counted set of permits, acquired and released by any thread.
//
// A zero-initialized value holds no permit. Call [[Swag.Semaphore.setPermits]] before the first
// acquisition, or release the initial permits explicitly. The count is the resource; the
// semaphore does not track which thread took a permit, so releasing one that was never acquired
// is a program error rather than a detected fault.
struct Semaphore
{
    // Serializes the permit count and its wait queue.
    mutex: Mutex

    // Wakes a waiter when a permit is returned.
    available: Condition

    // Permits currently free.
    permits: u32
}

impl Semaphore
{
    // Sets the number of free permits. Call it before any thread can acquire.
    mtd setPermits(count: u32)
    {
        .mutex.lock()
        .permits = count
        .mutex.unlock()
    }

    // Takes one permit, waiting until one is free.
    //
    // A waiting thread does not run ready work, so a task that waits here occupies its worker.
    // The permits must be returned by something that is already running.
    mtd acquire()
    {
        .mutex.lock()
        while .permits == 0
        {
            .available.wait(ref .mutex)
        }

        .permits -= 1
        .mutex.unlock()
    }

    // Takes one permit only if one is free, and returns whether it did.
    mtd tryAcquire()->bool
    {
        .mutex.lock()
        defer .mutex.unlock()
        if .permits == 0
        {
            return false
        }

        .permits -= 1
        return true
    }

    // Returns `count` permits and wakes that many waiters. Panics if the permit count would overflow.
    mtd release(count: u32 = 1)
    {
        if count == 0
        {
            return
        }

        .mutex.lock()
        if .permits > Swag.U32.Max - count
        {
            .mutex.unlock()
            Swag.safetyPanic("semaphore permit count overflow", #curlocation)
        }

        .permits += count
        .mutex.unlock()

        if count == 1
        {
            .available.wake()
        }
        else
        {
            .available.wakeAll()
        }
    }
}

// A rendezvous point that releases a fixed number of participants together.
//
// Every phase is independent: once `participants` threads have arrived, all of them resume and
// the barrier is ready for the next phase. A participant that leaves without arriving strands
// the others, so the participant count must match the threads that actually reach the barrier.
//
// > WARNING:
// > The participants must all be running. Tasks submitted to the worker pool are not: the pool
// > decides how many run at once, so a participant can wait for one the pool has not started.
// > Use a barrier between threads that own themselves.
struct Barrier
{
    // Serializes arrival counting.
    mutex: Mutex

    // Wakes the phase when the last participant arrives.
    released: Condition

    // Threads expected in one phase.
    participants: u32

    // Threads still missing from the current phase.
    waiting: u32

    // Phase number, so a late waiter cannot be released by the previous phase.
    phase: u32
}

impl Barrier
{
    // Sets how many participants one phase expects. Call it before any thread arrives.
    mtd setParticipants(count: u32)
    {
        .mutex.lock()
        .participants = count
        .waiting      = count
        .mutex.unlock()
    }

    // Waits until every participant of the current phase has arrived.
    //
    // Returns `true` to the participant that completed the phase, and `false` to the others.
    mtd arrive()->bool
    {
        .mutex.lock()

        if .participants <= 1
        {
            .mutex.unlock()
            return true
        }

        let current = .phase
        .waiting -= 1
        if .waiting == 0
        {
            .waiting = .participants
            .phase   += 1
            .mutex.unlock()
            .released.wakeAll()
            return true
        }

        while .phase == current
        {
            .released.wait(ref .mutex)
        }

        .mutex.unlock()
        return false
    }
}

// Returns `value`, and says that it can be an old one where the code writes it.
//
// In a source with [[Swag.StrictSafety]], what a lock guards is not written from a value that an earlier scope of this lock
// showed, since another task can have changed it between the two. The program tests again under the second lock, or writes
// this where the old value is what it wants.
func stale!{T}(value: T)->T => value

// Locks `syncObj` for the rest of the enclosing scope.
//
// The lock is released by the scope's exit, including an early return or a raised error.
#[Swag.Mixin]
func scopedLock!{T}(syncObj: *T)
{
    syncObj.lock()
    defer syncObj.unlock()
}

// Locks two objects for the rest of the enclosing scope.
//
// Every task takes them in the same order, whichever comes first here, so that two tasks that lock the same objects cannot
// wait for each other. The same object given twice is locked once.
#[Swag.Mixin]
func lockAll(first, second: *Mutex)
{
    lockTwo(first, second)
    defer unlockTwo(first, second)
}

// Locks two mutexes in the order of their addresses, or only one when they are the same.
//
// Prefer [[lockAll]], which releases them.
func lockTwo(first, second: *Mutex)
{
    let isFirst = cast(u64, first) <= cast(u64, second)
    let lowest  = isFirst ? first : second
    let highest = isFirst ? second : first
    lowest.lock()
    if lowest != highest
    {
        highest.lock()
    }
}

// Unlocks two mutexes that [[lockTwo]] locked.
func unlockTwo(first, second: *Mutex)
{
    second.unlock()
    if first != second
    {
        first.unlock()
    }
}

// Takes shared access to `syncObj` for the rest of the enclosing scope.
#[Swag.Mixin]
func scopedLockShared!{T}(syncObj: *T)
{
    syncObj.lockShared()
    defer syncObj.unlockShared()
}

// Holds what the two ends of a promise share.
private struct PromiseState!{T}
{
    allocator: maybe IAllocator     // Has this storage, whatever task releases it
    mutex:     Mutex
    changed:   Condition
    ends:      AtomicValue!{u32}     // Ends that still refer to it
    isGiven:   bool     // `value` is there
    isClosed:  bool     // The promise ended, or the value was taken
}

private impl PromiseState
{
    // Returns the place of the value, which follows the state.
    mtd valuePlace()->*T => cast(*T, cast([*] u8, me) + sharedOffset(#sizeof(PromiseState!{T}), #alignof(T)))
}

// Owes one value to the [[Swag.Promised]] end that [[Swag.promise]] makes with it.
//
// Its end closes the promise when nothing was given, so that nobody waits for a value that never comes. It moves to the task
// that gives the value. In a source with [[Swag.StrictSafety]], a function that still has one waits for no promise, and one lives only
// where a task owes it: in a variable, a parameter, a capture or a field of one of these.
#[Swag.NoCopy]
struct Promise!{T}
{
    #[Swag.Owns]
    internal state: maybe *void     // `PromiseState!{T}`
}

// Waits for the value of a [[Swag.Promise]].
#[Swag.NoCopy]
struct Promised!{T}
{
    #[Swag.Owns]
    internal state: maybe *void     // `PromiseState!{T}`
}

// Makes a promise: the end that owes a value, and the one that waits for it.
//
// ```swag
// let (giver, receiver) = Swag.promise!{u32}()
// var group: Swag.TaskGroup
// group.spawn(func|#move giver|() { giver.give(42) })
// let answer = expect receiver.wait()
// Swag.assert(answer == 42)
// expect group.join()
// ```
func promise!{T}()->(Promise!{T}, Promised!{T})
{
    var request: AllocatorRequest
    request.size      = sharedOffset(#sizeof(PromiseState!{T}), #alignof(T)) + #sizeof(T)
    request.alignment = #alignof(T) > #alignof(PromiseState!{T}) ? #alignof(T) : #alignof(PromiseState!{T})
    let allocator = Swag.getContext().defaultAllocator orelse __runtimeAllocator()
    allocator.alloc(ref request)
    if not request.address
    {
        Swag.panic("cannot allocate a promise", #curlocation)
    }

    let state = cast(*PromiseState!{T}, request.address)
    Swag.init(state)
    state.allocator = allocator
    state.ends.store(2)
    return (Promise!{T}{state: state}, Promised!{T}{state: state})
}

impl Promise
{
    // Gives the value, and wakes who waits for it. Only the first value counts: the next ones are released.
    mtd const give(value: #fwd T)
    {
        var owned: T = #fwd value
        let state    = cast(*PromiseState!{T}, unwrap .state)
        state.mutex.lock()
        if not state.isGiven and not state.isClosed
        {
            deref state.valuePlace() = #relocate owned
            state.isGiven = true
        }

        state.mutex.unlock()
        state.changed.wakeAll()
    }

    // Closes the promise when nothing was given.
    mtd opDrop()
        where drops T
        where never writes
    {
        if let shared = .state
        {
            let state = cast(*PromiseState!{T}, shared)
            state.mutex.lock()
            state.isClosed = true
            state.mutex.unlock()
            state.changed.wakeAll()
            releasePromise(state)
        }

        .state = null
    }
}

impl Promised
{
    // Waits for the value, and takes it.
    //
    // Raises [[Swag.PromiseClosed]] when the other end is gone without a value, and when the value was already taken. This wait
    // occupies its thread, so do not call it in a task of the shared pool.
    mtd const wait()->T fail
    {
        let state = cast(*PromiseState!{T}, unwrap .state)
        state.mutex.lock()
        while not state.isGiven and not state.isClosed
        {
            state.changed.wait(ref state.mutex)
        }

        if not state.isGiven
        {
            state.mutex.unlock()
            fail PromiseClosed{}
        }

        state.isGiven  = false
        state.isClosed = true
        var value: T = #relocate deref state.valuePlace()
        state.mutex.unlock()
        return value
    }

    // Returns whether [[Swag.Promised.wait]] would return at once.
    mtd const isReady()->bool
    {
        let state = cast(*PromiseState!{T}, unwrap .state)
        state.mutex.lock()
        defer state.mutex.unlock()
        return state.isGiven or state.isClosed
    }

    // Leaves the promise. What the other end gives then is released.
    mtd opDrop()
        where drops T
        where never writes
    {
        if let shared = .state
        {
            let state = cast(*PromiseState!{T}, shared)
            releasePromise(state)
        }

        .state = null
    }
}

// Raised by [[Swag.Promised.wait]] when no value will come.
struct PromiseClosed
{
    using base: BaseError = {"the promise ended without a value"}
}

// Leaves the state of a promise, which its last end releases.
private func releasePromise!{T}(state: *PromiseState!{T})
{
    if state.ends.sub(1) != 1
    {
        return
    }

    if state.isGiven
    {
        Swag.drop(state.valuePlace())
    }

    let allocator = state.allocator
    var request: AllocatorRequest
    request.address = state
    request.size    = sharedOffset(#sizeof(PromiseState!{T}), #alignof(T)) + #sizeof(T)
    allocator?.free(ref request)
}

// Returns the first place after `size` bytes where a value can be.
private func sharedOffset(size, alignment: u64)->u64 => (size + alignment - 1) & ~(alignment - 1)

// Holds what the two ends of a channel share. The values follow it.
private struct ChannelState!{T}
{
    allocator:  maybe IAllocator     // Has this storage, whatever task releases it
    mutex:      Mutex
    changed:    Condition             // One end at most waits for it
    ends:       AtomicValue!{u32}     // Ends that still refer to it
    places:     u64
    first:      u64      // Place of the oldest value
    count:      u64      // Values that wait
    isSent:     bool     // The end that sends is gone
    isReceived: bool     // The end that receives is gone
}

private impl ChannelState
{
    // Returns the place of a value, counted from the oldest one.
    mtd placeOf(index: u64)->*T
    {
        let first = cast([*] u8, me) + sharedOffset(#sizeof(ChannelState!{T}), #alignof(T))
        return cast(*T, first + ((.first + index) % .places) * #sizeof(T))
    }
}

// Sends values to the [[Swag.Receiver]] that [[Swag.channel]] makes with it.
//
// Its end closes the channel, so that nobody waits for a value that never comes. In a source with [[Swag.StrictSafety]], a function
// that has an end of a channel waits for nothing else than the other end of this channel, and one lives only where a task owes it: in a
// variable, a parameter, a capture or a field of one of these.
#[Swag.NoCopy]
struct Sender!{T}
{
    #[Swag.Owns]
    internal state: maybe *void     // `ChannelState!{T}`
}

// Receives the values of a [[Swag.Sender]], in their order.
#[Swag.NoCopy]
struct Receiver!{T}
{
    #[Swag.Owns]
    internal state: maybe *void     // `ChannelState!{T}`
}

// Makes a channel of `places` values: the end that sends, and the one that receives. Panics without a place.
//
// Each end is one value that moves, so that one task has it. A send waits while every place has a value.
//
// ```swag
// let (sender, receiver) = Swag.channel!{u32}(4)
// expect sender.send(42)
// let received = expect receiver.receive()
// Swag.assert(received == 42)
// ```
func channel!{T}(places: u64)->(Sender!{T}, Receiver!{T})
{
    let offset = sharedOffset(#sizeof(ChannelState!{T}), #alignof(T))
    if places == 0
    {
        Swag.panic("a channel needs at least one place", #curlocation)
    }

    if #sizeof(T) != 0 and places > (Swag.U64.Max - offset) / #sizeof(T)
    {
        Swag.panic("a channel has too many places", #curlocation)
    }

    var request: AllocatorRequest
    request.size      = offset + places * #sizeof(T)
    request.alignment = #alignof(T) > #alignof(ChannelState!{T}) ? #alignof(T) : #alignof(ChannelState!{T})
    let allocator = Swag.getContext().defaultAllocator orelse __runtimeAllocator()
    allocator.alloc(ref request)
    if not request.address
    {
        Swag.panic("cannot allocate a channel", #curlocation)
    }

    let state = cast(*ChannelState!{T}, request.address)
    Swag.init(state)
    state.allocator = allocator
    state.places    = places
    state.ends.store(2)
    return (Sender!{T}{state: state}, Receiver!{T}{state: state})
}

impl Sender
{
    // Sends a value, after a wait for a place when there is none.
    //
    // Raises [[Swag.ChannelClosed]] when the other end is gone, and releases the value. This wait occupies its thread, so do not
    // call it in a task of the shared pool.
    mtd send(value: #fwd T) fail
    {
        var owned: T = #fwd value
        let state    = cast(*ChannelState!{T}, unwrap .state)
        state.mutex.lock()
        while state.count == state.places and not state.isReceived
        {
            state.changed.wait(ref state.mutex)
        }

        if state.isReceived
        {
            state.mutex.unlock()
            fail ChannelClosed{}
        }

        deref state.placeOf(state.count) = #relocate owned
        state.count += 1
        state.mutex.unlock()
        state.changed.wakeAll()
    }

    // Returns whether [[Swag.Sender.send]] would return at once.
    mtd const isReady()->bool
    {
        let state = cast(*ChannelState!{T}, unwrap .state)
        state.mutex.lock()
        defer state.mutex.unlock()
        return state.count != state.places or state.isReceived
    }

    // Closes the channel. The other end still receives what was sent.
    mtd opDrop()
        where drops T
        where never writes
    {
        if let shared = .state
        {
            let state = cast(*ChannelState!{T}, shared)
            state.mutex.lock()
            state.isSent = true
            state.mutex.unlock()
            state.changed.wakeAll()
            releaseChannel(state)
        }

        .state = null
    }
}

impl Receiver
{
    // Waits for a value, and takes it.
    //
    // Raises [[Swag.ChannelClosed]] when the other end is gone and everything that it sent was taken. This wait occupies its thread,
    // so do not call it in a task of the shared pool.
    mtd receive()->T fail
    {
        let state = cast(*ChannelState!{T}, unwrap .state)
        state.mutex.lock()
        while state.count == 0 and not state.isSent
        {
            state.changed.wait(ref state.mutex)
        }

        if state.count == 0
        {
            state.mutex.unlock()
            fail ChannelClosed{}
        }

        var value: T = #relocate deref state.placeOf(0)
        state.first = (state.first + 1) % state.places
        state.count -= 1
        state.mutex.unlock()
        state.changed.wakeAll()
        return value
    }

    // Returns whether [[Swag.Receiver.receive]] would return at once.
    mtd const isReady()->bool
    {
        let state = cast(*ChannelState!{T}, unwrap .state)
        state.mutex.lock()
        defer state.mutex.unlock()
        return state.count != 0 or state.isSent
    }

    // Closes the channel. The next send fails, and what nobody took is released.
    mtd opDrop()
        where drops T
        where never writes
    {
        if let shared = .state
        {
            let state = cast(*ChannelState!{T}, shared)
            state.mutex.lock()
            state.isReceived = true
            state.mutex.unlock()
            state.changed.wakeAll()
            releaseChannel(state)
        }

        .state = null
    }
}

// Raised by [[Swag.Sender.send]] and [[Swag.Receiver.receive]] when the other end is gone.
struct ChannelClosed
{
    using base: BaseError = {"the other end of the channel is gone"}
}

// Leaves the state of a channel, which its last end releases.
private func releaseChannel!{T}(state: *ChannelState!{T})
{
    if state.ends.sub(1) != 1
    {
        return
    }

    for i in state.count
    {
        Swag.drop(state.placeOf(i))
    }

    let allocator = state.allocator
    var request: AllocatorRequest
    request.address = state
    request.size    = sharedOffset(#sizeof(ChannelState!{T}), #alignof(T)) + state.places * #sizeof(T)
    allocator?.free(ref request)
}

// A value that is made at its first use, and that every thread then reads without a lock.
//
// [[Swag.Once.get]] makes it with a closure, which one thread runs while the others wait. Nothing changes the value after, and it
// stays at its place, so that what `get` returns is valid as long as the `Once`. What the closure allocates comes from the
// default allocator of its thread, and not from the one of the context, which can end before the value.
//
// The closure cannot ask for the same `Once`: it would wait for itself, which is a panic.
//
// ```swag
// var g_Names: Swag.Once!{NameTable}
//
// func names()->*const NameTable => g_Names.get(func()->NameTable => NameTable.read())
// ```
//
// In a source with [[Swag.StrictSafety]], the closure runs under a lock of the `Once`: what it locks needs a level above, and
// [[Swag.Level]] on the variable gives this lock a level.
#[Swag.NoCopy]
struct Once!{T}
{
    // The lock comes first: the address of a value is also the one of its lock.
    private
    {
        lock:  Mutex
        isSet: AtomicValue!{u32}
        maker: AtomicValue!{u64}     // Thread that makes the value, or zero
        value: T
    }
}

impl Once
{
    // Returns the value, which `make` gives when no thread has asked for it yet.
    mtd get(make: func||()->T)->*const T
        where result from me
    {
        if .isSet.loadAcquire() == 0
        {
            .fill(make)
        }

        return ref .value
    }

    // Returns the value, or null when no thread has asked for it yet.
    mtd const tryGet()->maybe *const T
        where result from me
    {
        return .isSet.loadAcquire() != 0 ? ref .value : null
    }

    private mtd fill(make: func||()->T)
    {
        let thread = cast(u64, __hostCurrentThreadId())
        if .maker.load() == thread
        {
            Swag.panic("the closure of a 'Swag.Once' asks for the value that it makes", #curlocation)
        }

        .lock.lock()
        defer .lock.unlock()
        if .isSet.load() != 0
        {
            return
        }

        let context   = Swag.getContext()
        let allocator = context.allocator
        context.allocator = context.defaultAllocator
        .maker.store(thread)
        defer
        {
            .maker.store(0)
            context.allocator = allocator
        }

        .value = make()
        .isSet.storeRelease(1)
    }
}
