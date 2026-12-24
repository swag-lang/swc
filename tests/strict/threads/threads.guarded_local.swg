#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Low", "High")]
using Core

// A variable with a lock is of its function alone until a task can reach it. From then on, its fields need the lock.

struct Shared
{
    #[Swag.Level("Low")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    names: Array!{String}
}

func addsOne(shared: *Shared)
{
    Swag.scopedLock(ref shared.lock)
    shared.names.add(String.from("a"))
}

func readWhileShared()->u64 fail
{
    var shared: Shared
    var group:  Swag.TaskGroup
    group.spawn(func|ref shared|() { addsOne(ref shared); })
    let count = shared.names.count     // swc-expected-error {{strict_err_unguarded_storage}}
    try group.join()
    return count
}

func writtenWhileShared() fail
{
    var shared: Shared
    var group:  Swag.TaskGroup
    group.spawn(func|ref shared|() { addsOne(ref shared); })
    shared.names.clear()     // swc-expected-error {{strict_err_unguarded_storage}}
    try group.join()
}

func onTheNextTurn() fail
{
    var shared: Shared
    var group:  Swag.TaskGroup
    for 2
    {
        shared.names.clear()     // swc-expected-error {{strict_err_unguarded_storage}}
        group.spawn(func|ref shared|() { addsOne(ref shared); })
    }

    try group.join()
}

func viewTakenBefore() fail
{
    var shared: Shared
    shared.names.add(String.from("a"))
    let name = ref shared.names[0]
    var group: Swag.TaskGroup
    group.spawn(func|ref shared|() { addsOne(ref shared); })
    // The task also writes the elements, which ends the view.
    name.clear()     // swc-expected-error {{strict_err_lent_storage}} {{strict_err_ended_view}}
    try group.join()
}

// Right: no task has it yet.
func beforeTheTasks() fail
{
    var shared: Shared
    shared.names.add(String.from("a"))
    var group: Swag.TaskGroup
    group.spawn(func|ref shared|() { addsOne(ref shared); })
    try group.join()
}

// Right: both take the lock.
func underTheLock() fail
{
    var shared: Shared
    var group:  Swag.TaskGroup
    group.spawn(func|ref shared|() { addsOne(ref shared); })
    addsOne(ref shared)
    try group.join()
}

// Right: it is filled before the tasks, and both take the lock after that.
func filledBefore() fail
{
    var shared: Shared
    shared.names = Array!{String}{}
    var group: Swag.TaskGroup
    group.spawn(func|ref shared|() { addsOne(ref shared); })
    addsOne(ref shared)
    try group.join()
}

// Right: the same, with the lock taken here.
func filledBeforeTheLock() fail
{
    var shared: Shared
    shared.names = Array!{String}{}
    var group: Swag.TaskGroup
    group.spawn(func|ref shared|() { addsOne(ref shared); })
    scope
    {
        Swag.scopedLock(ref shared.lock)
        shared.names.clear()
    }

    try group.join()
}

// Right: the tasks have ended.
func filledAfterTheJoin() fail
{
    var shared: Shared
    var group:  Swag.TaskGroup
    group.spawn(func|ref shared|() { addsOne(ref shared); })
    try group.join()
    shared.names = Array!{String}{}
}
