#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a call keeps what an element of a list shows, and another call reads it after its end. The same read by its name
// is refused.

struct Node
{
    count: u64
}

struct Row
{
    #[Swag.View]
    node: maybe *Node
}

func countOf(row: *const Row)->u64
{
    let node = row.node
    return node ? node.count : 0
}

func keepFirst(kept: *Row, rows: *const Array!{*Row})
    where kept keeps rows
{
    if rows.count != 0
    {
        kept.node = rows[0].node
    }
}

func readsInCall()->u64
{
    var kept: Row
    var row:  Row
    if true
    {
        var node: Node
        var rows: Array!{*Row}
        row.node = ref node
        rows.add(ref row)
        keepFirst(ref kept, ref rows)
        row.node = null
    }

    return countOf(ref kept)         // swc-expected-error {{strict_err_ended_view}}
}

// Refused today.
func readsByName()->u64
{
    var kept: Row
    var row:  Row
    if true
    {
        var node: Node
        var rows: Array!{*Row}
        row.node = ref node
        rows.add(ref row)
        keepFirst(ref kept, ref rows)
        row.node = null
    }

    let node = kept.node             // swc-expected-error {{strict_err_ended_view}}
    return node ? node.count : 0
}
