#global #[Swag.StrictSafety]
#global private
using Core

// A view of what a lock guards ends with the scope of the lock, and is not lent to a task.

struct Cache
{
    #[Swag.Level("Cache")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    items: Array!{String}
}

struct Queue
{
    #[Swag.Level("First")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    items: Array!{String}
}

func addsWithTheLock(cache: *Cache)
    where holds cache.lock
{
    cache.items.add(String.from("a"))
}

func viewLeavesTheScope(cache: *Cache)->u64
{
    var text = ""
    scope
    {
        Swag.scopedLock(ref cache.lock)
        text = cache.items[0].toString()
    }

    return text.count     // swc-expected-error {{strict_err_ended_view}}
}

func viewLeavesTheFunction(cache: *Cache)->string
{
    Swag.scopedLock(ref cache.lock)
    return cache.items[0].toString()     // swc-expected-error {{strict_err_escaping_view}}
}

func viewKeptAcrossTheCall(cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    let text = cache.items[0].toString()
    addsWithTheLock(cache)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func lentUnderTheLock(cache: *Cache) fail
{
    var group: Swag.TaskGroup
    Swag.scopedLock(ref cache.lock)
    let items = ref cache.items
    group.spawn(func|items|() { items.clear(); })     // swc-expected-error {{strict_err_not_sendable}}
}

func viewAcrossTheWait(queue: *Queue)
    where waits First
{
    Swag.scopedLock(ref queue.lock)
    let first = ref queue.items[0]
    discard queue.lock.waitUntil(func|queue|()->bool => queue.items.count != 0, 100)
    discard first.length     // swc-expected-error {{strict_err_ended_view}}
}
