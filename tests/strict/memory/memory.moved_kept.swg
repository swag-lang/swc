#global #[Swag.StrictSafety]
#global private

using Core

// A value that comes with `#move` is the one of the function, and what it shows is not. The function can give it back or put it in a parameter
// without a clause: the caller sees where it went. A global variable has no caller that sees it.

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

struct Holder
{
    #[Swag.View]
    entry: Entry
}

struct Seat
{
    #[Swag.View]
    node: maybe *Node
}

tls shared: Holder

internal func keepInGlobal(entry: #move Entry)
{
    shared.entry = #move entry     // swc-expected-error {{strict_err_missing_clause}}
}

internal func keepInHolder(holder: *Holder, entry: #move Entry)
{
    holder.entry = #move entry
}

internal func back(entry: #move Entry)->Entry => #move entry

// The seat has no place for what moved, only for what is behind it.
internal func keepBehind(seat: *Seat, entry: #move Entry)
{
    let row = entry.row
    seat.node = row ? row.node : null     // swc-expected-error {{strict_err_missing_clause}}
}

func readsTheHolder()->u64
{
    var holder: Holder
    if true
    {
        var row: Row
        keepInHolder(ref holder, {ref row})
    }

    let row = holder.entry.row     // swc-expected-error {{strict_err_ended_view}}
    return row ? 1 : 0
}

func readsTheResult()->u64
{
    var entry: Entry
    if true
    {
        var row: Row
        entry = back({ref row})
    }

    let row = entry.row     // swc-expected-error {{strict_err_ended_view}}
    return row ? 1 : 0
}
