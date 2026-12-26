#global #[Swag.StrictSafety]
#global public
using Core

// `never locks` beside `drops T` says nothing of the end of `T`, which each caller adds for the real type.

struct Low
{
    #[Swag.Level("Cache")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    count: u32
}

struct Locker
{
    #[Swag.View]
    low: *Low
}

impl Locker
{
    mtd opDrop()
    {
        let low = .low
        Swag.scopedLock(ref low.lock)
        low.count += 1
    }
}

struct Box!{T}
{
    items: Array!{T}
    #[Swag.View]
    low: maybe *Low
}

impl Box
{
    // Right: the end of the values is for the callers, whatever their type.
    mtd clear()
        where ends .items
        where drops T
        where never locks
    {
        .items.clear()
    }

    mtd clearAndCount()
        where ends .items
        where drops T
        where never locks
    {
        .items.clear()
        if let low = .low
        {
            Swag.scopedLock(ref low.lock)     // swc-expected-error {{strict_err_effect}}
            low.count += 1
        }
    }
}

struct Cache
{
    #[Swag.Level("Cache")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    numbers: Box!{u32}
    #[Swag.GuardedBy("lock")]
    lockers: Box!{Locker}
}

func usesCounting(box: *Box!{Locker})
    where ends box.items
    where drops Locker
{
    box.clearAndCount()
}

func clearsLockers(cache: *Cache)
    where ends cache.lockers.items
    where drops Locker
    where locks Cache
{
    Swag.scopedLock(ref cache.lock)
    cache.lockers.clear()     // swc-expected-error {{strict_err_lock_order}}
}

func saysNothingOfIt(box: *Box!{Locker})
    where ends box.items
    where never locks
{
    box.clear()     // swc-expected-error {{strict_err_effect}}
}

func dropsAnother(box: *Box!{Locker})
    where ends box.items
    where drops Low
    where never locks
{
    box.clear()     // swc-expected-error {{strict_err_effect}}
}

func endsVariable(low: *Low)
    where drops Locker
{
    Swag.scopedLock(ref low.lock)
    low.count += 1
    var local: Array!{Locker}
    local.reserve(4)     // swc-expected-error {{strict_err_lock_order}}
}

func release!{T}(value: *T)
    where ends value
    where drops T
    where never locks
{
    #[Swag.Trusted("The caller gives the value up")]
    {
        Swag.drop(value)
    }
}

func releasesInTurn!{T}(value: *T)
    where ends value
    where drops T
    where never locks
{
    release(value)
}

func releasesUnderLock(cache: *Cache, value: *Locker)
    where ends value
    where drops Locker
    where locks Cache
{
    Swag.scopedLock(ref cache.lock)
    releasesInTurn(value)     // swc-expected-error {{strict_err_lock_order}}
}

// Right: the end of a number takes nothing.
func clearsNumbers(cache: *Cache)
    where ends cache.numbers.items
    where locks Cache
{
    Swag.scopedLock(ref cache.lock)
    cache.numbers.clear()
}

// Right: no lock is held, and the callers know the type.
func clearsFreely(box: *Box!{Locker})
    where ends box.items
    where drops Locker
    where never locks
{
    box.clear()
}

// Right.
func releasesFreely(value: *Locker)
    where ends value
    where drops Locker
    where locks Cache
{
    releasesInTurn(value)
}
