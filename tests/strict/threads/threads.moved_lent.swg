#global #[Swag.StrictSafety]
#global private
using Core

// A function that lent to a task what is made of atomics does not move it before the task ends: the task uses it by its operations,
// which a move goes around.

struct Counter
{
    count: Swag.AtomicValue!{u32}
}

func bump(counter: *Counter)
{
    discard counter.count.add(1)
}

func take(counter: #move Counter)
{
    var mine = #move counter
    bump(ref mine)
}

func toVariable() fail
{
    var one: Counter
    var group: Swag.TaskGroup
    group.spawn(func|ref one|() { bump(ref one) })
    var other = #move one     // swc-expected-error {{strict_err_lent_storage}}
    bump(ref other)
    try group.join()
}

func toCall() fail
{
    var one: Counter
    var group: Swag.TaskGroup
    group.spawn(func|ref one|() { bump(ref one) })
    take(#move one)     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

// Right: the task ended.
func afterJoin() fail
{
    var one:   Counter
    var apart: Counter
    var group: Swag.TaskGroup
    group.spawn(func|ref one|() { bump(ref one) })
    var moved = #move apart
    bump(ref moved)
    try group.join()
    var after = #move one
    bump(ref after)
}
