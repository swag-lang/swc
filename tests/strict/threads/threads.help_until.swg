#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Low", "High")]
using Core

// 'helpUntil' runs any work that is ready, so other tasks run on its thread, and one of them can wait for its task.

struct Low
{
    #[Swag.Level("Low")]
    lock: Swag.Mutex
}

func isDone()->bool => true

func underALock(low: *Low)
{
    Swag.scopedLock(ref low.lock)
    Swag.helpUntil(func() => isDone())     // swc-expected-error {{strict_err_lock_order}}
}

private func helps()
{
    Swag.helpUntil(func() => isDone())     // swc-expected-error {{strict_err_unbounded_wait}}
}

func underALockByAFunction(low: *Low)
{
    Swag.scopedLock(ref low.lock)
    helps()     // swc-expected-error {{strict_err_lock_order}}
}

// The work that it runs can wait for this task, so nothing says that it ends.
func withoutALimit(low: *Low)
{
    scope
    {
        Swag.scopedLock(ref low.lock)
    }

    Swag.helpUntil(func() => isDone())     // swc-expected-error {{strict_err_unbounded_wait}}
}

func insideATask() fail
{
    var group: Swag.TaskGroup
    group.spawn(func() { Swag.helpUntil(func() => isDone()); })     // swc-expected-error {{strict_err_unbounded_wait}}
    try group.join()
}

// Right: 'join' only waits for its children.
func joins(low: *Low) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|low|() { Swag.scopedLock(ref low.lock); })
    try group.join()
}
