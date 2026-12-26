#global #[Swag.StrictSafety]
#global public
using Core

// An owner of a type can hold an object that only starts with it. The locks that the end of this object takes must be those of the end of
// this type, since nothing else tells who ends the owner under a lock.

var g_Ended: Swag.AtomicValue!{u32}

struct Low
{
    #[Swag.Level("Cache")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    count: u32
}

struct Plain
{
    value: u32
}

impl Plain
{
    mtd opDrop() { discard g_Ended.add(1); }
}

struct Locker
{
    using base: Plain
    #[Swag.View]
    low: maybe *Low
}

impl Locker
{
    mtd opDrop()
    {
        if let low = .low
        {
            Swag.scopedLock(ref low.lock)
            low.count += 1
        }
    }
}

struct Named
{
    using base: Plain
    name:       String
}

func hides(low: *Low)->Own!{Plain}
    where result from low
{
    return Own!{Plain}.create(Locker{{1}, low})     // swc-expected-error {{strict_err_lock_order}}
}

// Right: this end takes no lock.
func holdsName()->Own!{Plain}
    where result from nothing
{
    return Own!{Plain}.create(Named{{1}, String.from("a")})
}

// Right: the owner has the type of what it holds.
func holdsLocker(low: *Low)->Own!{Locker}
    where result from low
{
    return Own!{Locker}.create(Locker{{1}, low})
}
