#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("First", "Second")]
using Core

// A wait that gives back its lock ends the views of what the lock guards, and has the highest lock.

struct Queue
{
    #[Swag.Level("First")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    items: Array!{String}
}

struct Other
{
    #[Swag.Level("Second")]
    lock: Swag.Mutex
}

func viewAcrossTheWait(queue: *Queue)
    where waits First
{
    Swag.scopedLock(ref queue.lock)
    let first = ref queue.items[0]
    discard queue.lock.waitUntil(func|queue|()->bool => queue.items.count != 0, 100)
    discard first.length     // swc-expected-error {{strict_err_ended_view}}
}

func underAnotherLock(queue: *Queue, other: *Other)
    where waits First
{
    Swag.scopedLock(ref queue.lock)
    Swag.scopedLock(ref other.lock)
    discard queue.lock.waitUntil(func|queue|()->bool => queue.items.count != 0, 100)     // swc-expected-error {{strict_err_lock_order}}
}

func onAnAtomic(queue: *Queue, stop: *const Swag.AtomicValue!{bool})
    where waits First
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|stop|()->bool => stop.load(), 100)     // swc-expected-error {{strict_err_unguarded_storage}}
}

func withoutALimit(queue: *Queue)
    where waits First
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|queue|()->bool => queue.items.count != 0, Swag.InfiniteWait)     // swc-expected-error {{strict_err_unbounded_wait}}
}

// Right.
func takenAfterTheWait(queue: *Queue)->u64
    where waits First
{
    Swag.scopedLock(ref queue.lock)
    if queue.lock.waitUntil(func|queue|()->bool => queue.items.count != 0, 100)
    {
        return queue.items[0].length
    }

    return 0
}
