#global #[Swag.StrictSafety]
#global public
using Core

// The checker asks for `where waits` alone when what a function waits for has no name, and no source can write it yet.

struct Queue
{
    #[Swag.GuardedBy("lock")]
    count: u32
    lock:  Swag.Mutex
}

// Right: the clause says that it waits, for anything.
func waitForAll(queue: *Queue)
    where waits
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|queue|()->bool => queue.count == 0, 100)
}
