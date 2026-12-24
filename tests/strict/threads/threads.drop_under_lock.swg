#global #[Swag.StrictSafety]
#global private
using Core

// The end of an 'Own' does what the end of its object does, and nothing more: an object that takes no lock can be released
// under one.

struct Item
{
    name: String
}

struct Low
{
    #[Swag.Level("Cache")]
    lock: Swag.Mutex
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
        Swag.scopedLock(ref .low.lock)
    }
}

struct Cache
{
    #[Swag.Level("Cache")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    items: Array!{Own!{Item}}
    #[Swag.GuardedBy("lock")]
    plain: Array!{Item}
    #[Swag.GuardedBy("lock")]
    lockers: Array!{Locker}
}

func clearsLockers(cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    cache.lockers.clear()     // swc-expected-error {{strict_err_lock_order}}
}

// Right.
func clearsPlain(cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    cache.plain.clear()
}

// Right: 'Item' only releases a text.
func clearsOwned(cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    cache.items.clear()
}

// Right.
func addsOwned(cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    cache.items.add(Own!{Item}.create(Item{String.from("a")}))
}
