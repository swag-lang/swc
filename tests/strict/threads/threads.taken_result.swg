#global #[Swag.StrictSafety]
#global private

// The result of `take` can be a structure, whose place the call receives before the task.

struct Totals
{
    counts: [4] u64
}

struct Work
{
    #[Swag.GuardedBy("lock")]
    count: u64
    lock:  Swag.Mutex
}

func waitsUnderALock(task: *Swag.Task!{Totals}, work: *Work)
    where waits
{
    Swag.scopedLock(ref work.lock)
    let totals = catch task.take() orelse {}     // swc-expected-error {{strict_err_lock_order}}
    work.count += totals.counts[0]
}

func triesUnderALock(task: *Swag.Task!{Totals}, work: *Work) fail
    where waits
{
    Swag.scopedLock(ref work.lock)
    let totals = try task.take()     // swc-expected-error {{strict_err_lock_order}}
    work.count += totals.counts[0]
}

func usesBeforeTheEnd()->u64 fail
{
    var sum: u64
    var task: Swag.Task!{Totals}
    task.submit(func|ref sum|()->Totals { sum += 1
        return {[sum, 0, 0, 0]} })
    sum += 1     // swc-expected-error {{strict_err_lent_storage}}
    let totals = try task.take()
    return totals.counts[0] + sum
}

// Right: the task ended.
func usesAfterTheEnd()->u64 fail
{
    var sum: u64
    var task: Swag.Task!{Totals}
    task.submit(func|ref sum|()->Totals { sum += 1
        return {[sum, 0, 0, 0]} })
    let totals = try task.take()
    sum += 1
    return totals.counts[0] + sum
}

// Right: the lock comes after the wait.
func locksAfterTheWait(task: *Swag.Task!{Totals}, work: *Work) fail
    where waits
{
    let totals = try task.take()
    Swag.scopedLock(ref work.lock)
    work.count += totals.counts[0]
}
