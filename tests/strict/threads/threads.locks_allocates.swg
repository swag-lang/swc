#global #[Swag.StrictSafety]
#global public
#global #[Swag.LevelOrder("Low", "High")]
using Core

// The locks of the runtime are above all the others and are never held during a call of the program, so allocating is not
// a lock that a caller has to know.

struct Cache
{
    #[Swag.Level("High")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    name: String
}

func takesOne(cache: *Cache)
    where never locks
{
    Swag.scopedLock(ref cache.lock)     // swc-expected-error {{strict_err_effect}}
}

func saysNothing(name: *String)
    where ends name
{
    name.clear()
}

func callsUnderTheLock(cache: *Cache, name: *String)
    where ends name
{
    Swag.scopedLock(ref cache.lock)
    saysNothing(name)     // swc-expected-error {{strict_err_lock_order}}
}

// Right: it only gives memory back.
func empties(name: *String)
    where ends name
    where never locks
{
    name.clear()
}

// Right: it only allocates.
func copyOf(text: string)->String
    where result from nothing
    where never locks => String.from(text)

// Right.
func emptiesUnderTheLock(cache: *Cache, name: *String)
    where ends name
    where ends cache.name
{
    Swag.scopedLock(ref cache.lock)
    empties(name)
    cache.name = copyOf("a")
}
