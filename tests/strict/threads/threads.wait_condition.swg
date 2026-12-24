#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Low", "High")]
using Core

// What the condition of a wait reads, who else can call it, and what the wait does to the functions around it.

struct Queue
{
    count: u32
    #[Swag.Level("High")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    items: Array!{u32}
    #[Swag.GuardedBy("lock")]
    isOpen: bool
}

struct Low
{
    #[Swag.Level("Low")]
    lock: Swag.Mutex
}

#[Swag.Level("High")]
var g_Lock: Swag.Mutex

#[Swag.GuardedBy("g_Lock")]
var g_Count: u32

func readsAnotherField(queue: *Queue)
    where waits High
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|queue|()->bool => queue.count != 0, 100)     // swc-expected-error {{strict_err_unguarded_storage}}
}

func readsAnotherObject(queue, other: *Queue)
    where waits High
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|other|()->bool => other.isOpen, 100)     // swc-expected-error {{strict_err_unguarded_storage}}
}

func readsAnotherGlobal(queue: *Queue)
    where waits High
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func()->bool => g_Count != 0, 100)     // swc-expected-error {{strict_err_unguarded_storage}}
}

var g_Plain: Swag.AtomicValue!{u32}

func readsAPlainGlobal(queue: *Queue)
    where waits High
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func()->bool => g_Plain.load() != 0, 100)     // swc-expected-error {{strict_err_unguarded_storage}}
}

func calledWithoutTheLock(queue: *Queue)->bool
    where waits High
{
    let condition = func|queue|()->bool => queue.isOpen     // swc-expected-error {{strict_err_unguarded_storage}}
    scope
    {
        Swag.scopedLock(ref queue.lock)
        discard queue.lock.waitUntil(condition, 100)     // swc-expected-error {{strict_err_unguarded_storage}}
    }

    return condition()
}

func withoutItsLock(queue: *Queue)
    where waits High
{
    discard queue.lock.waitUntil(func|queue|()->bool => queue.isOpen, 100)     // swc-expected-error {{strict_err_lock_order}}
}

func takesAnotherLock(queue: *Queue, low: *Low)
    where waits High
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|queue, low|()->bool     // swc-expected-error {{strict_err_lock_order}}
    {
        Swag.scopedLock(ref low.lock)     // swc-expected-error {{strict_err_lock_order}} {{strict_err_unguarded_storage}}
        return queue.isOpen
    }, 100)
}

func inATask(queue: *Queue) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|queue|()
    {
        Swag.scopedLock(ref queue.lock)
        discard queue.lock.waitUntil(func|queue|()->bool => queue.isOpen, 100)     // swc-expected-error {{strict_err_missing_clause}}
    })
    try group.join()
}

func waitsItself(queue: *Queue)
{
    Swag.scopedLock(ref queue.lock)
    discard queue.lock.waitUntil(func|queue|()->bool => queue.isOpen, 100)
}

func underALock(queue: *Queue, low: *Low)
{
    Swag.scopedLock(ref low.lock)
    waitsItself(queue)     // swc-expected-error {{strict_err_lock_order}}
}

func writesAnOldValue(queue: *Queue)
{
    Swag.scopedLock(ref queue.lock)
    let count = cast(u32, queue.items.count)
    discard queue.lock.waitUntil(func|queue|()->bool => queue.isOpen, 100)
    queue.items.resize(count + #wrap 1)     // swc-expected-error {{strict_err_stale_value}}
}

// Right: what it captured by value is its own, and the calls only read what the lock guards.
func reachesACount(queue: *Queue, wanted: u32)->bool
    where waits High
{
    Swag.scopedLock(ref queue.lock)
    return queue.lock.waitUntil(func|queue, wanted|()->bool => queue.isOpen and queue.items.count >= wanted, 100)
}

// Right: the lock of a variable of the program.
func ofAGlobal()->bool
    where waits High
{
    Swag.scopedLock(ref g_Lock)
    return g_Lock.waitUntil(func()->bool => g_Count != 0, 100)
}
