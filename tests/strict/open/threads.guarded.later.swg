#global #[Swag.StrictSafety]
#global private
using Core

// What a lock guards is reached with this lock of the same object, and its views end with the scope.

struct Cache
{
    #[Swag.Level("Cache")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    items: Array!{String}
}

struct Shared
{
    #[Swag.Level("Shared")]
    lock: Swag.RWLock
    #[Swag.GuardedBy("lock")]
    value: u32
}

#[Swag.Level("Globals")]
var g_Lock: Swag.Mutex

// Right.
#[Swag.GuardedBy("g_Lock")]
var g_Names: Array!{String}

func withoutTheLock(cache: *Cache)->u64
{
    return cache.items.count     // swc-expected-error {{strict_err_unguarded_storage}}
}

func withAnotherLock(first, second: *Cache)
{
    Swag.scopedLock(ref first.lock)
    second.items.clear()     // swc-expected-error {{strict_err_unguarded_storage}}
}

func afterTheScope(cache: *Cache)
{
    scope
    {
        Swag.scopedLock(ref cache.lock)
        cache.items.add(String.from("a"))
    }

    cache.items.clear()     // swc-expected-error {{strict_err_unguarded_storage}}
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

func objectChanges(a, other: *Cache)
{
    var cache = a
    Swag.scopedLock(ref cache.lock)
    cache = other
    cache.items.clear()     // swc-expected-error {{strict_err_unguarded_storage}}
}

func writtenByAReader(shared: *Shared)
{
    Swag.scopedLockShared(ref shared.lock)
    shared.value = 1     // swc-expected-error {{strict_err_unguarded_storage}}
}

func globalAlone()
{
    g_Names.clear()     // swc-expected-error {{strict_err_unguarded_storage}}
}

func addsWithTheLock(cache: *Cache)
    where holds cache.lock
{
    cache.items.add(String.from("a"))
}

func callsWithoutTheLock(cache: *Cache)
{
    addsWithTheLock(cache)     // swc-expected-error {{strict_err_unguarded_storage}}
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

// Right.
func withTheLock(cache: *Cache)->u64
{
    Swag.scopedLock(ref cache.lock)
    addsWithTheLock(cache)
    return cache.items.count
}

// Right: a copy leaves the scope.
func copyLeaves(cache: *Cache)->String
{
    Swag.scopedLock(ref cache.lock)
    let copy = cache.items[0]
    return copy
}

// Right.
func readByAReader(shared: *Shared)->u32
{
    Swag.scopedLockShared(ref shared.lock)
    return shared.value
}

// Right: nobody else has a local yet.
func beforeAnyoneElse()->Cache
{
    var cache: Cache
    cache.items.add(String.from("a"))
    return cache
}
