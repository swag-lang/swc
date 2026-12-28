#global #[Swag.StrictSafety]
#global private
using Core

// Right programs: locals, copies and atomics that a checker of races could refuse.

func passesNumbers(count: u32)->u32 fail
{
    var results: [4] u32
    var group:   Swag.TaskGroup
    let limit = count * 2
    group.spawn(func|ref results, limit|() { results[0] = limit })
    try group.join()
    return results[0]
}

func nestedGroups() fail
{
    var total: Swag.AtomicValue!{u32}
    var outer: Swag.TaskGroup
    outer.spawn(func|ref total|()
    {
        var inner: Swag.TaskGroup
        inner.spawn(func|ref total|() { total.add(1) })
        inner.wait()
    })
    try outer.join()
    discard total.load()
}

func groupOfEachTurn() fail
{
    var name = String.from("a")
    for _ in 3
    {
        var group: Swag.TaskGroup
        group.spawn(func|ref name|() { name.append("b") })
        try group.join()
        name.append("c")
    }
}

func taskWithAResult()->u32 fail
{
    var task: Swag.Task!{u32}
    let number = 4_u32
    task.submit(func|number|()->u32 => number * 2)
    return try task.take()
}
