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
        var pause = 1_u32
        let start = __hostMonotonicTicks()
        let limit = cast(u64, milliseconds) * __hostMonotonicFrequency() / 1_000
        while not condition()
        {
            let spent = __hostMonotonicTicks() - start
            if spent >= limit
            {
                return false
            }

            let rest = cast(u32, (limit - spent) * 1_000 / __hostMonotonicFrequency()) + 1
            discard never.waitFor(me, rest < pause ? rest : pause)
            pause = pause < LongestPause ? pause * 2 : pause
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
