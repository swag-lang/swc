#global #[Swag.StrictSafety]
#global private
using Core

// A call keeps what an element of a list shows, and another call reads it after its end: what a call receives leads to objects behind its views.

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

    return countOf(ref kept)     // swc-expected-error {{strict_err_ended_view}}
}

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

    let node = kept.node     // swc-expected-error {{strict_err_ended_view}}
    return node ? node.count : 0
}

// Right: only the list ends.
func onlyRows()->u64
{
    var kept: Row
    var row:  Row
    var node: Node
    if true
    {
        var rows: Array!{*Row}
        row.node = ref node
        rows.add(ref row)
        keepFirst(ref kept, ref rows)
    }

    return countOf(ref kept)
}

// Right: the same by its name.
func onlyRowsByName()->u64
{
    var kept: Row
    var row:  Row
    var node: Node
    if true
    {
        var rows: Array!{*Row}
        row.node = ref node
        rows.add(ref row)
        keepFirst(ref kept, ref rows)
    }

    let one = kept.node
    return one ? one.count : 0
}

struct Outer
{
    #[Swag.View]
    row: maybe *Row
}

struct Far
{
    #[Swag.View]
    outer: maybe *Outer
}

func nodeOf(outer: *const Outer)->u64
{
    let row = outer.row
    return row ? countOf(row) : 0
}

func nodeFar(far: *const Far)->u64
{
    let outer = far.outer
    return outer ? nodeOf(outer) : 0
}

func keepRow(outer: *Outer, rows: *const Array!{*Row})
    where outer keeps rows
{
    if rows.count != 0
    {
        outer.row = rows[0]
    }
}

func keepOuter(far: *Far, list: *const Array!{*Outer})
    where far keeps list
{
    if list.count != 0
    {
        far.outer = list[0]
    }
}

func outerInCall()->u64
{
    var outer: Outer
    var row:   Row
    var rows:  Array!{*Row}
    rows.add(ref row)
    keepRow(ref outer, ref rows)
    if true
    {
        var node: Node
        row.node = ref node
    }

    return nodeOf(ref outer)     // swc-expected-error {{strict_err_ended_view}}
}

func farInCall()->u64
{
    var far:   Far
    var outer: Outer
    var row:   Row
    var list:  Array!{*Outer}
    list.add(ref outer)
    outer.row = ref row
    if true
    {
        var node: Node
        row.node = ref node
        keepOuter(ref far, ref list)
        outer.row = null
    }

    return nodeFar(ref far)     // swc-expected-error {{strict_err_ended_view}}
}

func farKept()->u64
{
    var kept:  Row
    var far:   Far
    var outer: Outer
    var row:   Row
    var list:  Array!{*Outer}
    list.add(ref outer)
    outer.row = ref row
    far.outer = ref outer
    if true
    {
        var node: Node
        var rows: Array!{*Row}
        rows.add(ref row)
        row.node = ref node
        keepFirst(ref kept, ref rows)
        row.node = null
    }

    if let next = far.outer
    {
        let found = nodeOf(next)             // swc-expected-error {{strict_err_ended_view}}
        return found + countOf(ref kept)     // swc-expected-error {{strict_err_ended_view}}
    }

    return 0
}
