#global #[Swag.StrictSafety]
#global public
using Core

// `where waits` alone says that a function waits for something without a level. Who calls it has no lock, and says it too.

struct Queue
{
    #[Swag.GuardedBy("lock")]
    count: u32
    lock:  Swag.Mutex
}

func saysNothing(queue: *Queue)
{
    waitForAll(queue)     // swc-expected-error {{strict_err_missing_clause}}
}

func underALock(queue: *Queue, other: *Swag.Mutex)
    where waits
{
    Swag.scopedLock(other)
    waitForAll(queue)     // swc-expected-error {{strict_err_lock_order}}
}

// Right: the clause says that it waits, for anything.
func waitForAll(queue: *Queue)
    where waits
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|queue|()->bool => queue.count == 0, 100)
}

// Right.
func waitsToo(queue: *Queue)->void where waits => waitForAll(queue)

// Right.
func waitsAtTheEnd(queue: *Queue, count: u32)
    where waits
    when count != 0
{
    waitForAll(queue)
}

// Right: the word is an ordinary name in a condition.
func isTold(waits: bool, count: u32)->u32
    when waits or count == 0
{
    return count
}
