#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("First", "Second")]
using Core

// The calls of a function with an erased parameter share one body. What it needs and takes is judged at each call.

struct Guarded
{
    #[Swag.Level("First")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    value: u32
}

struct Counter
{
    using guarded: Guarded
    count:         u32
}

struct Other
{
    using guarded: Guarded
    #[Swag.Level("Second")]
    higher: Swag.Mutex
}

func add!{T is Guarded}(host: *T)
    where holds host.lock
{
    host.value += 1
}

func lockAndAdd!{T is Guarded}(host: *T)
{
    Swag.scopedLock(ref host.lock)
    host.value += 1
}

func unguarded!{T is Guarded}(host: *T)
{
    host.value += 1     // swc-expected-error {{strict_err_unguarded_storage}}
}

func withoutLock(counter: *Counter)
{
    add(counter)     // swc-expected-error {{strict_err_unguarded_storage}}
    unguarded(counter)
}

func underTheHigher(other: *Other)
{
    Swag.scopedLock(ref other.higher)
    lockAndAdd(other)     // swc-expected-error {{strict_err_lock_order}}
}

func neverLocks(counter: *Counter)
    where never locks
{
    lockAndAdd(counter)     // swc-expected-error {{strict_err_effect}}
}

// Right: the same functions with the other type.
func withLock(other: *Other)
{
    Swag.scopedLock(ref other.lock)
    add(other)
}

// Right.
func underNothing(counter: *Counter)
{
    lockAndAdd(counter)
}
