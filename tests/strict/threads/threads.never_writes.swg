#global #[Swag.StrictSafety]
#global private
using Core

// 'never writes' keeps what is known across a call, and another task can change what is known. So a function that lets one run does not
// have it, whatever its own code writes.

struct Queue
{
    #[Swag.Level("Queue")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    count: u32
    #[Swag.GuardedBy("lock")]
    items: Array!{u32}
}

tls var g_Count: u32

func joinsATask() fail
    where never writes
{
    var group: Swag.TaskGroup
    group.spawn(func() { g_Count = 1; })     // swc-expected-error {{strict_err_effect}}
    try group.join()     // swc-expected-error {{strict_err_effect}}
}

func runsALoop()
    where never writes
{
    parallel for 4 { g_Count = 1; }     // swc-expected-error {{strict_err_effect}}
}

func waitsForAnother(queue: *Queue)
    where holds queue.lock
    where waits Queue
    where never writes
{
    discard queue.lock.waitUntil(func|queue|()->bool => queue.count != 0, 100)     // swc-expected-error {{strict_err_effect}}
}

func half(count: u32)->u32
    where count != 0
{
    return 100 / count
}

func keepsWhatTheLockGuards(queue: *Queue)->u32
    where waits Queue
{
    Swag.scopedLock(ref queue.lock)
    if queue.count == 0
    {
        return 0
    }

    discard half(queue.count)
    discard queue.lock.waitUntil(func|queue|()->bool => not queue.items.isEmpty(), 100)
    return half(queue.count)     // swc-expected-error {{strict_err_unproven_condition}}
}

func keepsWhatTheThreadHas()->u32 fail
{
    if g_Count == 0
    {
        return 0
    }

    var group: Swag.TaskGroup
    group.spawn(func() { g_Count = 0; })
    try group.join()
    return half(g_Count)     // swc-expected-error {{strict_err_unproven_condition}}
}
