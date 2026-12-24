#global #[Swag.StrictSafety]
#global private
using Core

// 'const' in a capture only reads the variable, and what it shows can still be written through it.

func throughASlice() fail
{
    var values: [4] u32
    let part = values[0 until 4]
    var group:  Swag.TaskGroup
    group.spawn(func|const part|() { part[0] = 1; })
    values[1] = values[0]     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func lentForReadingTwice() fail
{
    var values: [4] u32
    let part = values[0 until 4]
    var group:  Swag.TaskGroup
    group.spawn(func|const values|() { discard values[0]; })
    group.spawn(func|const part|() { part[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func variableWritten() fail
{
    var count = 1_u32
    var group: Swag.TaskGroup
    group.spawn(func|const count|() { discard count; })
    count = 2     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

// Right.
func readsInTurns()->u64
{
    var total: Swag.AtomicValue!{u64}
    var names: Array!{String}
    names.add(String.from("a"))
    parallel for |const names, ref total| index in names.count
    {
        total.add(names[index].length + names[0].length)
    }

    return total.load()
}

// Right.
func readsText(names: *const Array!{String})->u64 fail
{
    var total: Swag.AtomicValue!{u64}
    let count = names.count
    var group: Swag.TaskGroup
    group.spawn(func|const count, ref total|() { total.add(count); })
    group.spawn(func|const count, ref total|() { total.add(count + 1); })
    try group.join()
    return total.load() + count
}
