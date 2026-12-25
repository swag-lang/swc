#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a function receives a value with `#move`, and keeps what an object that the value shows shows in its turn. It
// needs no clause, and its caller does not see it.

struct Node
{
    count: u64
}

struct Row
{
    #[Swag.View]
    node: maybe *Node
}

struct Entry
{
    #[Swag.View]
    row: maybe *Row
}

struct Seat
{
    #[Swag.View]
    node: maybe *Node
}

func keep(seat: *Seat, entry: #move Entry)
{
    let row   = entry.row
    seat.node = row ? row.node : null
}

func keepWithClause(seat: *Seat, entry: #move Entry)
    where seat keeps entry
{
    let row   = entry.row
    seat.node = row ? row.node : null
}

func moves()->u64
{
    var seat: Seat
    var row:  Row
    if true
    {
        var node: Node
        row.node = ref node
        var entry: Entry = {ref row}
        keep(ref seat, #move entry)
        row.node = null
    }

    let node = seat.node             // swc-expected-error {{strict_err_ended_view}}
    return node ? node.count : 0
}

// Refused today.
func movesWithClause()->u64
{
    var seat: Seat
    var row:  Row
    if true
    {
        var node: Node
        row.node = ref node
        var entry: Entry = {ref row}
        keepWithClause(ref seat, #move entry)
        row.node = null
    }

    let node = seat.node             // swc-expected-error {{strict_err_ended_view}}
    return node ? node.count : 0
}
