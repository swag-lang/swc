#global #[Swag.StrictSafety]
#global private
using Core

// A wait on a condition gives the lock back: what was read before is old, even where the wait is trusted.

struct Counter
{
    #[Swag.Level("Counter")]
    lock:    Swag.Mutex
    changed: Swag.Condition
    #[Swag.GuardedBy("lock")]
    total: u32
}

func addsAcrossAWait(counter: *Counter)
{
    Swag.scopedLock(ref counter.lock)
    let seen = counter.total

    #[Swag.Trusted("a task signals the condition")]
    scope
    {
        counter.changed.wait(ref counter.lock)
    }

    counter.total = seen + 1     // swc-expected-error {{strict_err_stale_value}}
}

// Right: read once the wait is over.
func addsAfterAWait(counter: *Counter)
{
    Swag.scopedLock(ref counter.lock)

    #[Swag.Trusted("a task signals the condition")]
    scope
    {
        counter.changed.wait(ref counter.lock)
    }

    counter.total += 1
}
