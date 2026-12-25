#global #[Swag.StrictSafety]
#global private
using Core

// The views and the values taken from a variable before a task has it, and the paths that lead to the use.

struct Shared
{
    count: u32
    #[Swag.Level("Shared")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    total: u32
    #[Swag.GuardedBy("lock")]
    names: Array!{String}
}

struct First
{
    #[Swag.GuardedBy("lock")]
    names: Array!{u32}
    #[Swag.Level("First")]
    lock: Swag.Mutex
}

func adds(shared: *Shared)
{
    Swag.scopedLock(ref shared.lock)
    shared.total += #wrap 1
}

func addsToFirst(first: *First)
{
    Swag.scopedLock(ref first.lock)
    first.names.add(1)
}

func fieldTakenBefore() fail
{
    var first: First
    let names = ref first.names
    var group: Swag.TaskGroup
    group.spawn(func|ref first|() { addsToFirst(ref first); })
    names.clear()     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func onOnePath(test: bool) fail
{
    var first: First
    var group: Swag.TaskGroup
    if test
    {
        group.spawn(func|ref first|() { addsToFirst(ref first); })
    }

    first.names.clear()     // swc-expected-error {{strict_err_unguarded_storage}}
    try group.join()
}

func anotherLock() fail
{
    var first, other: First
    var group:        Swag.TaskGroup
    group.spawn(func|ref first|() { addsToFirst(ref first); })
    scope
    {
        Swag.scopedLock(ref other.lock)
        first.names.clear()     // swc-expected-error {{strict_err_unguarded_storage}}
        other.names.clear()
    }

    try group.join()
}

func throughAFunction(group: *Swag.TaskGroup, first: *First)
{
    group.spawn(func|first|() { addsToFirst(first); })
}

func startedElsewhere() fail
{
    var first: First
    var group: Swag.TaskGroup
    throughAFunction(ref group, ref first)
    first.names.clear()     // swc-expected-error {{strict_err_unguarded_storage}}
    try group.join()
}

// Right: another variable, and the same one after its task.
func apart() fail
{
    var first, other: First
    var group:        Swag.TaskGroup
    group.spawn(func|ref first|() { addsToFirst(ref first); })
    other.names.clear()
    try group.join()
    first.names.clear()
}

// Right: a copy of the value.
func copiedBefore()->u32 fail
{
    var shared: First
    let count = cast(u32, shared.names.count)
    var group:  Swag.TaskGroup
    group.spawn(func|ref shared|() { addsToFirst(ref shared); })
    try group.join()
    return count
}

// Right: each turn joins.
func eachTurnJoins() fail
{
    var first: First
    for 3
    {
        first.names.clear()
        var group: Swag.TaskGroup
        group.spawn(func|ref first|() { addsToFirst(ref first); })
        try group.join()
    }
}

func sharedHasAPlainField(shared: *Shared) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|shared|() { adds(shared); })
    shared.count = 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}
