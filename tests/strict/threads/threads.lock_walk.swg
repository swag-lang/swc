#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Low", "High")]
using Core

// The locks that are held follow the scopes, the branches and the loops, and calls of the same source are read.

struct Low
{
    #[Swag.Level("Low")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    count: u32
    #[Swag.GuardedBy("lock")]
    names: Array!{String}
    #[Swag.GuardedBy("lock")]
    cells: [4] u32
}

struct High
{
    #[Swag.Level("High")]
    lock: Swag.RWLock
    #[Swag.GuardedBy("lock")]
    names: Array!{String}
    #[Swag.GuardedBy("lock")]
    cells: [4] u32
}

struct Pair
{
    low:  Low
    high: High
}

// Right: each way out releases the lock.
func leavesEarly(low: *Low, stop: bool)->u32
{
    Swag.scopedLock(ref low.lock)
    if stop
    {
        return low.count
    }

    low.count += 1
    return low.count
}

// Right: one lock for each turn.
func oncePerTurn(low: *Low)
{
    for _ in 4
    {
        Swag.scopedLock(ref low.lock)
        low.count += 1
        if low.count == 3
        {
            continue
        }

        if low.count == 4
        {
            break
        }
    }
}

func afterTheLoop(low: *Low)
{
    for _ in 4
    {
        Swag.scopedLock(ref low.lock)
        low.count += 1
    }

    low.count = 0     // swc-expected-error {{strict_err_unguarded_storage}}
}

func onOneBranch(low: *Low, test: bool)
{
    if test
    {
        Swag.scopedLock(ref low.lock)
        low.count = 1
    }
    else
    {
        low.count = 2     // swc-expected-error {{strict_err_unguarded_storage}}
    }
}

// Right: an object in another one has its own lock.
func inAPair(pair: *Pair)
{
    Swag.scopedLock(ref pair.low.lock)
    Swag.scopedLock(ref pair.high.lock)
    pair.low.count     = 1
    pair.high.cells[2] = 1
}

func ofTheOtherHalf(pair: *Pair)
{
    Swag.scopedLock(ref pair.low.lock)
    pair.high.cells[2] = 1     // swc-expected-error {{strict_err_unguarded_storage}}
}

func elementByAReader(high: *High, index: u64)
{
    Swag.scopedLockShared(ref high.lock)
    high.cells[index] = 1     // swc-expected-error {{strict_err_unguarded_storage}}
}

func methodByAReader(high: *High)
{
    Swag.scopedLockShared(ref high.lock)
    high.names.clear()     // swc-expected-error {{strict_err_unguarded_storage}}
}

func throughAViewByAReader(high: *High)
{
    Swag.scopedLockShared(ref high.lock)
    let cell = ref high.cells[1]
    deref cell = 1     // swc-expected-error {{strict_err_unguarded_storage}}
}

// Right.
func countsByAReader(high: *High)->u64
{
    Swag.scopedLockShared(ref high.lock)
    return high.names.count + high.cells[0]
}

func sharedTwice(high: *High)
{
    Swag.scopedLockShared(ref high.lock)
    Swag.scopedLockShared(ref high.lock)     // swc-expected-error {{strict_err_lock_order}}
}

func fromAnArray(all: [..] *Low, first, second: u64)
{
    Swag.scopedLock(ref all[first].lock)
    all[second].count = 1     // swc-expected-error {{strict_err_unguarded_storage}}
}

// Right: the object is named once.
func fromAnArrayNamed(all: [..] *Low, first: u64)
{
    let low = all[first]
    Swag.scopedLock(ref low.lock)
    low.count = 1
}

struct Holder
{
    #[Swag.View]
    low: *Low
}

func objectReplaced(holder: *Holder, other: *Low)
{
    Swag.scopedLock(ref holder.low.lock)
    holder.low       = other
    holder.low.count = 1     // swc-expected-error {{strict_err_unguarded_storage}}
}

func deepLock(high: *High)
{
    Swag.scopedLock(ref high.lock)
}

func deep(high: *High, again: u32)
{
    if again != 0
    {
        deeper(high, again - 1)
    }

    deepLock(high)
}

func deeper(high: *High, again: u32)
{
    deep(high, again)
}

func throughACircle(low: *Low, high: *High)
{
    Swag.scopedLock(ref low.lock)
    deepLock(high)
    deep(high, 1)     // swc-expected-error {{strict_err_lock_order}}
}

func twoLevelsTogether(low: *Low, other: *Low, cache: *Cached)
{
    Swag.lockAll(ref low.lock, ref other.lock)
    low.count   = 1
    other.count = 1
    Swag.scopedLock(ref cache.lock)
}

struct Cached
{
    #[Swag.Level("High")]
    lock: Swag.Mutex
}

func twoLevelsApart(low: *Low, cache: *Cached)
{
    Swag.lockAll(ref low.lock, ref cache.lock)     // swc-expected-error {{strict_err_lock_order}}
}

func byHand(low: *Low)
{
    low.lock.lock()             // swc-expected-error {{strict_err_untrusted_operation}}
    defer low.lock.unlock()     // swc-expected-error {{strict_err_untrusted_operation}}
    low.count = 1
}

func trustedByHand(low: *Low)
{
    #[Swag.Trusted("Released at the end")]
    {
        low.lock.lock()
    }

    low.count = 1
    #[Swag.Trusted("Taken above")]
    {
        low.lock.unlock()
    }

    low.count = 2     // swc-expected-error {{strict_err_unguarded_storage}}
}

func onOnePath(low: *Low, test: bool)
{
    #[Swag.Trusted("Wrong on purpose")]
    if test
    {
        low.lock.lock()
    }

    low.count = 1     // swc-expected-error {{strict_err_unguarded_storage}}
    #[Swag.Trusted("Wrong on purpose")]
    if test
    {
        low.lock.unlock()
    }
}

func releasedInALoop(low: *Low)
{
    Swag.scopedLock(ref low.lock)
    #[Swag.Trusted("Wrong on purpose")]
    for _ in 4
    {
        low.count += 1
        low.lock.unlock()     // swc-expected-error {{strict_err_unguarded_storage}}
    }
}
