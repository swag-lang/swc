#global #[Swag.StrictSafety]
#global private
using Core

// Two tasks do not write the same storage, and a closure that captures by 'ref' starts one task.

func sameVariable() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += 1 })
    group.spawn(func|ref total|() { total += 1 })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func readerAndWriter() fail
{
    var total = 0_u32
    let shown = ref total
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += 1 })
    group.spawn(func|shown|() { discard deref shown + 1 })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func eachTurn() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    for _ in 2
    {
        group.spawn(func|ref total|() { total += 1 })     // swc-expected-error {{strict_err_shared_write}}
    }

    try group.join()
}

func sameClosure(group: *Swag.TaskGroup, body: func||())
{
    group.spawn(body)
    group.spawn(body)     // swc-expected-error {{strict_err_shared_write}}
}

func sameElement(values: *Array!{u32}) fail
{
    var group: Swag.TaskGroup
    let left  = ref values[0]
    let right = ref values[1]
    group.spawn(func|left|() { deref left += 1 })
    group.spawn(func|right|() { deref right += 1 })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

// Right: they are apart.
func twoVariables() fail
{
    var left  = 0_u32
    var right = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|ref left|() { left += 1 })
    group.spawn(func|ref right|() { right += 1 })
    try group.join()
}

// Right: the first one ended.
func oneAfterAnother() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += 1 })
    try group.join()
    group.spawn(func|ref total|() { total += 1 })
    try group.join()
}

// Right: an atomic is for everyone.
func atomic() fail
{
    var total: Swag.AtomicValue!{u32}
    var group: Swag.TaskGroup
    for _ in 2
    {
        group.spawn(func|ref total|() { total.add(1) })
    }

    discard total.load()
    try group.join()
}

// Right: every task reads.
func readers() fail
{
    let name = String.from("a")
    let text = name.toString()
    var group: Swag.TaskGroup
    for _ in 2
    {
        group.spawn(func|text|() { discard text.count })
    }

    try group.join()
}
