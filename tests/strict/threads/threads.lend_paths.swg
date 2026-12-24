#global #[Swag.StrictSafety]
#global private
using Core

// What is lent follows the variables, the calls of the same source, the loops and the fields.

struct Pair
{
    left, right: u32
}

struct Shown
{
    #[Swag.View]
    value:  *u32
    number: u32
}

func startsIt(group: *Swag.TaskGroup, value: *u32)
{
    group.spawn(func|value|() { deref value += 1; })
}

func startsAndWaits(value: *u32) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|value|() { deref value += 1; })
    try group.join()
}

func startsThroughAnother(group: *Swag.TaskGroup, value: *u32)
{
    startsIt(group, value)
}

func throughACall() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    startsThroughAnother(ref group, ref total)
    total += 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func givenTwice() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    startsIt(ref group, ref total)
    startsThroughAnother(ref group, ref total)     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

// Right: the call waits for the task.
func waitedByTheCall() fail
{
    var total = 0_u32
    try startsAndWaits(ref total)
    total += 1
}

func usedOnTheNextTurn() fail
{
    var total = 0_u32
    var other = 0_u32
    var group: Swag.TaskGroup
    for i in 3
    {
        other += total     // swc-expected-error {{strict_err_lent_storage}}
        if i == 1
        {
            startsIt(ref group, ref total)     // swc-expected-error {{strict_err_shared_write}}
            break
        }
        else if i == 0
        {
            startsIt(ref group, ref total)     // swc-expected-error {{strict_err_shared_write}}
            continue
        }
    }

    try group.join()
    discard other
}

func throughAField() fail
{
    var pair:  Pair
    var group: Swag.TaskGroup
    group.spawn(func|ref left = pair.left|() { left += 1; })
    pair.left = 2     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

// Right: the other field.
func anotherField() fail
{
    var pair:  Pair
    var group: Swag.TaskGroup
    group.spawn(func|ref left = pair.left|() { left += 1; })
    pair.right = 2
    try group.join()
}

func wholeObject() fail
{
    var pair:  Pair
    var group: Swag.TaskGroup
    group.spawn(func|ref left = pair.left|() { left += 1; })
    let copy = pair     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
    discard copy
}

func throughAStruct() fail
{
    var total = 0_u32
    let shown = Shown{ref total, 1}
    var group: Swag.TaskGroup
    group.spawn(func|shown|() { deref shown.value += 1; })
    total = 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func throughOneOfTwo(test: bool) fail
{
    var left  = 0_u32
    var right = 0_u32
    var shown = ref left
    if test
    {
        shown = ref right
    }

    var group: Swag.TaskGroup
    group.spawn(func|shown|() { deref shown += 1; })
    left = 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
    right = 1
}

func throughAnElement() fail
{
    var values: Array!{u32}
    values.resize(4)
    let cell = values.opIndexPtr(1)
    var group: Swag.TaskGroup
    group.spawn(func|cell|() { deref cell += 1; })
    values.resize(8)     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

// Right: the group of a turn ends with it.
func innerGroup() fail
{
    var total = 0_u32
    var outer: Swag.TaskGroup
    for 2
    {
        var inner: Swag.TaskGroup
        inner.spawn(func|ref total|() { total += 1; })
    }

    outer.spawn(func|ref total|() { total += 1; })
    try outer.join()
    total += 1
}

func waitsForATask()
{
    var total = 0_u32
    var task: Swag.Task!{void}
    task.submit(func|ref total|() { total += 1; })
    total += 1     // swc-expected-error {{strict_err_lent_storage}}
    task.wait()
    total += 1
}

func unknownPointer(find: func()->*u32) fail
{
    let value = find()
    var group: Swag.TaskGroup
    group.spawn(func|value|() { deref value += 1; })     // swc-expected-error {{strict_err_not_sendable}}
    try group.join()
}

func returnedWhileLent(group: *Swag.TaskGroup, value: *u32)->u32
{
    startsIt(group, value)
    return deref value     // swc-expected-error {{strict_err_lent_storage}}
}

// Right: the text belongs to the program.
func constantText() fail
{
    let text = "abc"
    var group: Swag.TaskGroup
    group.spawn(func|text|() { discard text.count; })
    group.spawn(func|text|() { discard text.count; })
    try group.join()
}
