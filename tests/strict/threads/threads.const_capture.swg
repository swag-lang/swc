#global #[Swag.StrictSafety]
#global private
using Core

// 'const' in a capture lends a variable for reading: both read, and nobody writes until 'join'.

func countOf(names: *const Array!{String})->u64
{
    var total = 0_u64
    for name in names
    {
        total += name.length
    }

    return total
}

func clearedWhileLent() fail
{
    var total: Swag.AtomicValue!{u64}
    var names: Array!{String}
    var group: Swag.TaskGroup
    group.spawn(func|ref total, const names|() { total.add(countOf(ref names)); })
    names.clear()     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func lentToAWriter() fail
{
    var names: Array!{String}
    var group: Swag.TaskGroup
    group.spawn(func|const names|() { discard names.count; })
    group.spawn(func|ref names|() { names.clear(); })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

// Right.
func readWhileLent()->u64 fail
{
    var total: Swag.AtomicValue!{u64}
    var names: Array!{String}
    var group: Swag.TaskGroup
    group.spawn(func|ref total, const names|() { total.add(countOf(ref names)); })
    group.spawn(func|ref total, const names|() { total.add(names.count); })
    let count = names.count
    try group.join()
    names.clear()
    return total.load() + count
}
