#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
using Core

// A condition gives the lock back while it waits: another task can end what the lock guards.

struct Queue
{
    lock:  Swag.Mutex
    ready: Swag.Condition
    #[Swag.GuardedBy("lock")]
    items: Array!{u32}
}

impl Queue
{
    // Wrong: the view was taken before the wait.
    mtd readsOld()->u32
        where waits
    {
        Swag.scopedLock(ref .lock)
        let items = .items.toSlice()
        discard .ready.waitFor(ref .lock, 10)
        return items.count ? items[0] : 0     // swc-expected-error {{strict_err_ended_view}}
    }

    // Right: it is taken after.
    mtd readsNew()->u32
        where waits
    {
        Swag.scopedLock(ref .lock)
        discard .ready.waitFor(ref .lock, 10)
        let items = .items.toSlice()
        return items.count ? items[0] : 0
    }

    // Right: a number shows nothing.
    mtd readsCount()->u64
        where waits
    {
        Swag.scopedLock(ref .lock)
        let count = .items.count
        discard .ready.waitFor(ref .lock, 10)
        return count
    }

    // Wrong: the same with a loop, whose second turn reads the view of the first one.
    mtd readsAgain()->u32
        where waits
    {
        Swag.scopedLock(ref .lock)
        let items = .items.toSlice()
        var sum: u32
        for _ in 3
        {
            sum += items.count ? items[0] : 0     // swc-expected-error {{strict_err_ended_view}}
            discard .ready.waitFor(ref .lock, 10)
        }

        return sum
    }
}
