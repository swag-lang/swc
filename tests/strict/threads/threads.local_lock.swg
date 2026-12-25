#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Low", "High")]
using Core

// A lock in a variable that no task has needs no clause, since nobody else can wait for it.

struct Low
{
    #[Swag.Level("Low")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    count: u32
}

func adds(low: *Low)
{
    Swag.scopedLock(ref low.lock)
    low.count += #wrap 1
}

func givenToATask() fail
    where never locks
{
    var low:   Low
    var group: Swag.TaskGroup
    group.spawn(func|ref low|() { adds(ref low); })     // swc-expected-error {{strict_err_effect}}
    scope
    {
        Swag.scopedLock(ref low.lock)     // swc-expected-error {{strict_err_effect}}
        low.count = 0
    }

    try group.join()     // swc-expected-error {{strict_err_effect}}
}

func ofAParameter(low: *Low)
    where never locks
{
    Swag.scopedLock(ref low.lock)     // swc-expected-error {{strict_err_effect}}
    low.count = 0
}

func takenTwice()
    where never locks
{
    var low: Low
    Swag.scopedLock(ref low.lock)
    Swag.scopedLock(ref low.lock)     // swc-expected-error {{strict_err_lock_order}}
    low.count = 0
}

func lent()
{
    var low:   Low
    var group: Swag.TaskGroup
    group.spawn(func|ref low|() { adds(ref low); })
    Swag.scopedLock(ref low.lock)
    low.count = 0
}

func callsLent()
    where never locks
{
    lent()     // swc-expected-error {{strict_err_effect}}
}

func throughAnother()->u32
{
    var low: Low
    scope
    {
        Swag.scopedLock(ref low.lock)
        low.count += 1
    }

    adds(ref low)
    return 0
}

func callsThroughAnother()
    where never locks
{
    // 'adds' says nothing of the lock that it receives.
    discard throughAnother()     // swc-expected-error {{strict_err_effect}}
}

func keepsItsLock()->u32
{
    var low: Low
    Swag.scopedLock(ref low.lock)
    low.count += 1
    return low.count
}

// Right: what it calls keeps its lock too.
func callsKept()->u32
    where never locks
{
    return keepsItsLock()
}

// Right.
func keptHere()->u32
    where never locks
{
    var low: Low
    Swag.scopedLock(ref low.lock)
    low.count += 1
    return low.count
}
