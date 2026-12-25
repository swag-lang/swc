#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a clause says that a function keeps one field of a parameter, and its body keeps another field. The caller sees
// only the field that the clause names, so it misses the end of what the other one shows.

struct Node
{
    count: u64
}

struct Table
{
    #[Swag.View]
    first:  maybe *Node
    #[Swag.View]
    second: maybe *Node
    items:  Array!{u64}
    #[Swag.View]
    shown:  maybe [..] const u64
}

struct Seat
{
    #[Swag.View]
    node:  maybe *Node
    #[Swag.View]
    items: maybe [..] const u64
}

// Right: the clause names what is kept.
public func keepFirst(seat: *Seat, table: *Table)
    where seat keeps table.first
{
    seat.node = table.first
}

public func keepSecond(seat: *Seat, table: *Table)
    where seat keeps table.first
{
    seat.node = table.second     // swc-expected-error {{strict_err_missing_clause}}
}

// The field that the clause names owns its items, and the other one shows those of something else.
public func keepShown(seat: *Seat, table: *Table)
    where seat keeps table.items
{
    seat.items = table.shown     // swc-expected-error {{strict_err_missing_clause}}
}

// Accepted too: here is the harm.
public func reads()->u64
{
    var seat:  Seat
    var table: Table
    if true
    {
        var node: Node
        table.second = ref node
        keepSecond(ref seat, ref table)
        table.second = null
    }

    let node = seat.node
    return node ? node.count : 0
}

// Refused today: a result is compared with the field that its clause names.
public func second(table: *Table)->maybe *Node
    where result from table.first
{
    return table.second     // swc-expected-error {{strict_err_wrong_result}}
}
