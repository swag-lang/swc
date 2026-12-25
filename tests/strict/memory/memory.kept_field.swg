#global #[Swag.StrictSafety]
#global private
using Core

// A clause names what is kept. The caller looks there, so a function that keeps something else of the same parameter is refused.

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

// Right for its own clauses: the harm of `keepSecond` would be here.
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

// A result is compared with the field that its clause names too.
public func second(table: *Table)->maybe *Node
    where result from table.first
{
    return table.second     // swc-expected-error {{strict_err_wrong_result}}
}

// The table has nodes of its own nowhere, so that the clause is about what its addresses show, whatever the field.
public func keepOne(seat: *Seat, table: *Table)
    where seat keeps table
{
    seat.node = table.second
}

struct Link
{
    count: u64
    #[Swag.View]
    next:  maybe *Link
}

struct Hook
{
    #[Swag.View]
    link: maybe *Link
}

// The parameter is a link: the clause means this one, and not the next one.
public func keepNextOfLink(hook: *Hook, link: *Link)
    where hook keeps link
{
    hook.link = link.next     // swc-expected-error {{strict_err_missing_clause}}
}

public func keepLink(hook: *Hook, link: *Link)
    where hook keeps link
{
    hook.link = link
}

public func keepNext(hook: *Hook, link: *Link)
    where hook keeps link.next
{
    hook.link = link.next
}

// The caller knows which of the two is kept.
public func endsTheOther()->u64
{
    var last = Link{count: 1}
    var hook: Hook
    if true
    {
        var link = Link{next: ref last}
        keepNext(ref hook, ref link)
    }

    let kept = hook.link
    return kept ? kept.count : 0
}

public func endsTheKept()->u64
{
    var hook: Hook
    if true
    {
        var link: Link
        keepLink(ref hook, ref link)
    }

    let kept = hook.link     // swc-expected-error {{strict_err_ended_view}}
    return kept ? kept.count : 0
}
