#global #[Swag.StrictSafety]
#global private
using Core

// What a function leaves to a task of a group is only known where the function is called by its name.

func start(group: *Swag.TaskGroup, total: *u32)
    where lends total to group
{
    group.spawn(func|total|() { deref total += 1 })
}

func run(call: func(*Swag.TaskGroup, *u32)) fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    call(ref group, ref total)
    try group.join()
}

func asValue() fail
{
    try run(ref start)     // swc-expected-error {{strict_err_missing_clause}}
}

interface IStart
{
    mtd start(group: *Swag.TaskGroup, total: *u32)
}

struct Starter {}

impl IStart for Starter
{
    mtd impl start(group: *Swag.TaskGroup, total: *u32)     // swc-expected-error {{strict_err_missing_clause}}
        where lends total to group
    {
        group.spawn(func|total|() { deref total += 1 })
    }
}

// Right: by its name.
func byName() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    start(ref group, ref total)
    try group.join()
}
