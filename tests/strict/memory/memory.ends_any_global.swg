#global #[Swag.StrictSafety]
#global public
using Core

// A variable of the program can lead to the objects of a type, and a signature does not say which variables a call reads. Then a
// function repeats `ends any`, whatever it gives to its call.

struct Item
{
    name: String
}

struct Table
{
    items: HandleTable!{Item}
}

impl Table
{
    mtd release(handle: Handle!{Item})
        where ends me
        where ends any Item
    {
        discard .items.remove(handle)
    }
}

private var g_Lock: Swag.Mutex

#[Swag.GuardedBy("g_Lock")]
private var g_Shared: Table

func fill(table: *Table)->Handle!{Item}
    where ends table
{
    Swag.scopedLock(ref g_Lock)
    if let found = g_Shared.items.find({0, 1})
    {
        return table.items.add(found)
    }

    return {0, 0}
}

func releases()
{
    var table: Table
    let handle = fill(ref table)
    table.release(handle)     // swc-expected-error {{strict_err_missing_clause}}
}
