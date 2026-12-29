#global #[Swag.StrictSafety]
#global private
using Core

// What a task group has in its own variable can be dropped before the group waits: fields drop in the reverse order of their
// declarations, and elements in their order.

struct Data
{
    values: [4] u32
}

struct GroupFirst
{
    group: Swag.TaskGroup
    data:  Data
}

struct DataFirst
{
    data:  Data
    group: Swag.TaskGroup
}

func endsBefore()
{
    var both: GroupFirst
    both.group.spawn(func|ref values = both.data|() { values.values[0] = 9 })     // swc-expected-error {{strict_err_escaping_view}}
}

func element()
{
    var all: [2] DataFirst
    all[1].group.spawn(func|ref values = all[0].data|() { values.values[0] = 9 })     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: the data has a variable of its own, declared before the group.
func apart()
{
    var data:  Data
    var group: Swag.TaskGroup
    group.spawn(func|ref values = data|() { values.values[0] = 9 })
}
