#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Outer", "Inner")]
using Core

// A lock that is a variable of the function keeps its level when the build adds its own tests around the writes before it.

struct Desk
{
    #[Swag.Level("Outer")]
    outer: Swag.Mutex
    #[Swag.Level("Inner")]
    inner: Swag.Mutex
    count: u32
}

func counts(desk: *Desk, total: *u32)
{
    deref total = 1
    deref total += 2
    desk.count  = deref total
    #[Swag.Level("Inner")]
    var lock: Swag.Mutex
    Swag.scopedLock(ref desk.outer)
    Swag.scopedLock(ref lock)
    desk.count += 1
}

func countsBack(desk: *Desk, total: *u32)
{
    deref total = 1
    deref total += 2
    desk.count  = deref total
    #[Swag.Level("Outer")]
    var lock: Swag.Mutex
    Swag.scopedLock(ref desk.inner)
    Swag.scopedLock(ref lock)     // swc-expected-error {{strict_err_lock_order}}
    desk.count += 1
}
