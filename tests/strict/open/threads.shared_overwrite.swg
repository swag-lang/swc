#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: an object made of atomics or locks is written as a whole, or one of its atomics is, with no synchronization,
// while another task uses it. A task that captures such an object is judged as if it only used its operations.

struct Counter
{
    count: Swag.AtomicValue!{u32}
}

func reset(counter: *Counter)
{
    deref counter = {}
}

func bump(counter: *Counter)
{
    discard counter.count.add(1)
}

func byCall() fail
{
    var one: Counter
    var group: Swag.TaskGroup
    group.spawn(func|ref one|() { reset(ref one) })
    bump(ref one)     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func whole() fail
{
    var one: Counter
    var group: Swag.TaskGroup
    group.spawn(func|ref one|() { one = {} })
    bump(ref one)     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func oneField() fail
{
    var one: Counter
    var group: Swag.TaskGroup
    group.spawn(func|ref one|() { one.count = {} })
    group.spawn(func|ref one|() { bump(ref one) })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func turns()
{
    var one: Counter
    parallel for |ref one| i in 8
    {
        if i == 0
        {
            one = {}     // swc-expected-error {{strict_err_shared_write}}
        }
        else
        {
            bump(ref one)
        }
    }
}
