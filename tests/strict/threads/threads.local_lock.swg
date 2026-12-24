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

// Right.
func keptHere()->u32
    where never locks
{
    var low: Low
    Swag.scopedLock(ref low.lock)
    low.count += 1
    return low.count
}
