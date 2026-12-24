#global #[Swag.StrictSafety]
#global private
using Core

// What a variable shows is lent with the variable that a task receives by its address.

func throughRef() fail
{
    var values: [4] u32
    var part = values[0 until 4]
    var group:  Swag.TaskGroup
    group.spawn(func|ref part|() { part[0] = 1; })
    values[0] = 2     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func throughAPointer() fail
{
    var value: u32
    var shown = ref value
    var group: Swag.TaskGroup
    group.spawn(func|ref shown|() { deref shown = 1; })
    value = 2     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func turnsShareIt()
{
    var values: [4] u32
    var part = values[0 until 4]
    parallel for |ref part| 4
    {
        part[0] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right.
func eachItsOwn()
{
    var values: [4] u32
    let part = values[0 until 4]
    parallel for |const part| index in 4
    {
        part[index] = 1
    }

    values[0] = 2
}
