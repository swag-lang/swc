#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Low", "High")]
using Core

// A closure sees the object that it captured by value as one place, so its lock and its fields are of the same object.

struct Low
{
    #[Swag.Level("Low")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    count: u32
}

func withoutTheLock(low: *Low) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|low|() { low.count = 1; })     // swc-expected-error {{strict_err_unguarded_storage}}
    try group.join()
}

func lockOfTheOther(low, other: *Low) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|low, other|()
    {
        Swag.scopedLock(ref low.lock)
        other.count = 1     // swc-expected-error {{strict_err_unguarded_storage}}
    })
    try group.join()
}

// Right: what a closure captured by value does not change.
func inATask(low: *Low) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|low|()
    {
        Swag.scopedLock(ref low.lock)
        low.count = 1
    })
    try group.join()
}

// Right.
func inPartitions(low: *Low)
{
    parallel for |low| _ in 4
    {
        Swag.scopedLock(ref low.lock)
        low.count += #wrap 1
    }
}
