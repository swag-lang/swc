#global #[Swag.StrictSafety]
#global private
using Core

// What a closure, a struct or a pointer shows goes with it, to a call as to a task, however deep it is.

struct Shown
{
    #[Swag.View]
    value: *u32
}

func runs(callback: func||())
{
    callback()
}

func adds(shown: *const Shown)
{
    deref shown.value += #wrap 1
}

func throughAStructArgument() fail
{
    var total = 0_u32
    let shown = Shown{ref total}
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += #wrap 1; })
    adds(shown)     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func throughTwoPointers() fail
{
    var total = 0_u32
    let shown = Shown{ref total}
    let both  = ref shown
    var group: Swag.TaskGroup
    group.spawn(func|both|() { adds(both); })
    total = 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func closureInAClosure() fail
{
    var total = 0_u32
    let add   = func|ref total|() { total += #wrap 1; }
    let two   = func|const add|() { add(); add(); }
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += #wrap 1; })
    two()     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func closureGivenToTwoTasks() fail
{
    var total = 0_u32
    let add   = func|ref total|() { total += #wrap 1; }
    var group: Swag.TaskGroup
    group.spawn(func|const add|() { add(); })
    group.spawn(func|const add|() { add(); })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func closureStartedAndUsed() fail
{
    var total = 0_u32
    let add   = func|ref total|() { total += #wrap 1; }
    var group: Swag.TaskGroup
    group.spawn(add)
    add()     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func closureInEachTurn()
{
    var total = 0_u32
    let add   = func|ref total|() { total += #wrap 1; }
    parallel for |const add| 4
    {
        add()     // swc-expected-error {{strict_err_shared_write}}
    }
}

func closureGivenInEachTurn()
{
    var total = 0_u32
    let add   = func|ref total|() { total += #wrap 1; }
    parallel for |const add| 4
    {
        runs(add)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func structInEachTurn()
{
    var total = 0_u32
    let shown = Shown{ref total}
    parallel for |shown| 4
    {
        adds(shown)     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right: both only read.
func bothRead()->u32 fail
{
    var total = 1_u32
    let read  = func|const total|()->u32 { return total; }
    var group: Swag.TaskGroup
    group.spawn(func|const total|() { discard total + 1; })
    let seen = read()
    try group.join()
    return seen
}

// Right: the closure captured an atomic.
func countsInBoth()->u32 fail
{
    var total: Swag.AtomicValue!{u32}
    let add = func|ref total|() { total.add(1); }
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total.add(1); })
    add()
    try group.join()
    return total.load()
}

// Right: the closure belongs to the turn.
func ownClosure()
{
    var values: [4] u32
    parallel for |ref values| index in 4
    {
        var own = 0_u32
        let add = func|ref own|() { own += 1; }
        add()
        values[index] = own
    }
}
