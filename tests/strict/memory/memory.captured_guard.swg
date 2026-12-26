#global #[Swag.StrictSafety]
#global private
using Core

// A closure that changes a field of what it captured by reference ends the views of this field, and not the lock next to it.

struct Shared
{
    #[Swag.Level("Shared")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    name: String
}

// Right: the lock is another field of the variable.
func inATask() fail
{
    var shared: Shared
    var group:  Swag.TaskGroup
    group.spawn(func|ref shared|()
    {
        Swag.scopedLock(ref shared.lock)
        shared.name.clear()
    })
    try group.join()
}

// Right: the same in a function.
func inAFunction(shared: *Shared)
{
    Swag.scopedLock(ref shared.lock)
    shared.name.clear()
}
