#global #[Swag.StrictSafety]
#global private
using Core

// A task has for itself a structure that owns a list, and what the structure borrows stays shared.

struct Job
{
    names:  Array!{u32}
    values: maybe [..] const u32
}

struct Work
{
    names:  Array!{u32}
    values: maybe [..] u32
}

struct Counter
{
    #[Swag.View]
    total: *u32
}

struct Holder
{
    names: Array!{u32}
    #[Swag.View]
    node:  maybe *const Counter
}

// A `const` parameter that leads to something that can be written.
func behindConst(node: *const Counter) fail
{
    var group: Swag.TaskGroup
    for i in 4_u32
    {
        var one = Holder{names: {}, node: node}
        one.names.add(i)
        group.spawn(func|#move one|() { if let shown = one.node { deref shown.total += 1 } })     // swc-expected-error {{strict_err_shared_write}}
    }

    try group.join()
}

func writableInALoop(values: [..] u32) fail
{
    var group: Swag.TaskGroup
    for i in 4_u32
    {
        var one = Work{names: {}, values: values}
        one.names.add(i)
        group.spawn(func|#move one|() { if let shown = one.values { shown[0] = 1 } })     // swc-expected-error {{strict_err_shared_write}}
    }

    try group.join()
}

func localInALoop() fail
{
    var cells: [4] u32
    var group: Swag.TaskGroup
    for i in 4_u32
    {
        var one = Work{names: {}, values: cells}
        one.names.add(i)
        group.spawn(func|#move one|() { if let shown = one.values { shown[0] = 1 } })     // swc-expected-error {{strict_err_shared_write}}
    }

    try group.join()
}

func writtenBeside(values: [..] u32) fail
{
    var one = Work{names: {}, values: values}
    var group: Swag.TaskGroup
    group.spawn(func|#move one|() { if let shown = one.values { discard shown[0] } })
    values[0] = 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func stillBorrows(values: [..] u32) fail
{
    var one = Work{names: {}, values: values}
    var group: Swag.TaskGroup
    group.spawn(func|#move one|() { if let shown = one.values { shown[0] = 1 } })
    values[0] = 2     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

// Right: the variable is new when it is written again.
func movedThenNew(values: [..] const u32) fail
{
    var one = Job{names: {}, values: values}
    var group: Swag.TaskGroup
    group.spawn(func|#move one|() { discard one.names.count
        discard one.values != null })
    one = Job{names: {}, values: values}
    try group.join()
}

// Right: each turn gives its own job.
func movedInALoop(values: [..] const u32) fail
{
    var group: Swag.TaskGroup
    for i in 4_u32
    {
        var one = Job{names: {}, values: values}
        one.names.add(i)
        group.spawn(func|#move one|() { discard one.names.count
            discard one.values != null })
    }

    try group.join()
}
