#global #[Swag.StrictSafety]
#global private
using Core

// The condition of 'waitUntil' only reads: it runs any number of times.

struct Queue
{
    #[Swag.Level("Queue")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    items: Array!{u32}
    #[Swag.GuardedBy("lock")]
    isOpen: bool
    #[Swag.GuardedBy("lock")]
    count: Swag.AtomicValue!{u32}
}

func writes(queue: *Queue)
    where waits Queue
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|queue|()->bool
    {
        queue.isOpen = false     // swc-expected-error {{strict_err_unguarded_storage}}
        return true
    }, 100)
}

func writesAnAtomic(queue: *Queue)
    where waits Queue
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|queue|()->bool => queue.count.exchange(0) != 0, 100)     // swc-expected-error {{strict_err_unguarded_storage}}
}

func writesAnElement(queue: *Queue)
    where waits Queue
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|queue|()->bool
    {
        queue.items[0] = 1     // swc-expected-error {{strict_err_unguarded_storage}}
        return true
    }, 100)
}

func writesInACall(queue: *Queue)
    where waits Queue
    where ends queue.items
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|queue|()->bool
    {
        queue.items.clear()     // swc-expected-error {{strict_err_unguarded_storage}}
        return true
    }, 100)
}

func waitsWithTheLock(queue: *Queue)
    where holds queue.lock
    where waits Queue
{
    discard queue.lock.waitUntil(func|queue|()->bool => queue.isOpen, 100)
}

// The callee gives back the lock of its caller, which cannot know it.
func callsUnderTheLock(queue: *Queue)
    where waits Queue
{
    Swag.scopedLock(ref queue.lock)
    waitsWithTheLock(queue)     // swc-expected-error {{strict_err_lock_order}}
}

// Right: it writes in its own variables.
func countsForItself(queue: *Queue)
    where waits Queue
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|queue|()->bool
    {
        var wanted = queue.count.load()
        wanted += #wrap 1
        return queue.items.count >= wanted
    }, 100)
}

// Right: an element that nothing writes.
func readsAnElement(queue: *Queue)
    where waits Queue
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|queue|()->bool => queue.items.count != 0 and queue.items[0] == 1, 100)
}
