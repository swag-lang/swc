#global #[Swag.StrictSafety]
#global private
using Core

// The call of a closure uses what it captured by reference, wherever the closure was written.

func writtenBefore() fail
{
    var total = 0_u32
    let add   = func|ref total|() { total += #wrap 1; }
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += #wrap 1; })
    add()     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func writtenAfter() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += #wrap 1; })
    let add = func|ref total|() { total += #wrap 1; }
    add()     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func onlyReads()->u32 fail
{
    var total = 0_u32
    let read  = func|ref total|()->u32 { return total; }
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += #wrap 1; })
    let seen = read()     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
    return seen
}

func byPointer(place: *u32, group: *Swag.TaskGroup)
{
    let add = func|place|() { deref place += #wrap 1; }
    group.spawn(func|place|() { deref place += #wrap 1; })
    add()     // swc-expected-error {{strict_err_lent_storage}}
}

func runs(callback: func||())
{
    callback()
}

func passedToAFunction() fail
{
    var total = 0_u32
    let add   = func|ref total|() { total += #wrap 1; }
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += #wrap 1; })
    runs(add)     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

// Right.
func afterJoin() fail
{
    var total = 0_u32
    let add   = func|ref total|() { total += #wrap 1; }
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += #wrap 1; })
    try group.join()
    add()
}

// Right: the closure uses something else.
func ofAnotherVariable() fail
{
    var total, other = 0_u32
    let add = func|ref other|() { other += #wrap 1; }
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += #wrap 1; })
    add()
    try group.join()
}
