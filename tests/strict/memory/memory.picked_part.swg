#global #[Swag.StrictSafety]
#global private
using Core

// A variable shows either a field of an object, or something that a call found in the same object.

struct Item
{
    cost:   u32
    active: u32
}

struct Table
{
    items: Array!{Item}
    head:  u32
}

// The signature says that the result shows any part of the table.
public func at(table: *Table, index: u64)->*Item
{
    return ref table.items[index]
}

func readsAfterTheEnd(table: *Table, isFirst: bool)->u32
{
    let link = isFirst ? ref at(table, 0).active : ref table.head
    table.items.clear()
    return deref link     // swc-expected-error {{strict_err_ended_view}}
}

func readsAnotherOne(table: *Table, isFirst: bool)->u32
{
    let item = at(table, 0)
    table.items.clear()
    let cost = item.cost     // swc-expected-error {{strict_err_ended_view}}
    let link = isFirst ? ref at(table, 0).active : ref table.head
    return deref link + cost
}

func readsInALoop(table: *Table)->u32
{
    let item = at(table, 0)
    table.items.clear()
    var cost = item.cost     // swc-expected-error {{strict_err_ended_view}}
    var link = ref table.head
    while deref link != 0
    {
        cost += #wrap 1
        link = ref at(table, deref link).active
    }

    return cost
}

// Right: the public function says what it ends.
public func endsWhatItSays(table: *Table, isFirst: bool)->u32
    where ends table.items
{
    table.items.clear()
    table.items.add(Item{1, 2})
    let link = isFirst ? ref at(table, 0).active : ref table.head
    return deref link
}
