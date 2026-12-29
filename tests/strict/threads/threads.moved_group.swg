#global #[Swag.StrictSafety]
#global private
using Core

// A task group that is moved takes its tasks away from the variable that the loans were judged with.

func returned()->Swag.TaskGroup
{
    var total = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += 1 })
    return #move group     // swc-expected-error {{strict_err_escaping_view}}
}

func intoList()
{
    var total: Array!{u32}
    var list:  Array!{Swag.TaskGroup}
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total.add(1) })
    list.add(#move group)     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: the tasks are done.
func waited()->Swag.TaskGroup fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += 1 })
    try group.join()
    return #move group
}

// Right: the tasks have their own.
func ownValues()->Swag.TaskGroup
{
    let value = 1_u32
    var group: Swag.TaskGroup
    group.spawn(func|value|() { discard value })
    return #move group
}
