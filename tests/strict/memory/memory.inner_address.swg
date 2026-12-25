#global #[Swag.StrictSafety]
#global private

using Core

// A value has the address of a part of an object, and this part is not always the first of the object. A call that receives the value reads the
// views of the part that the address shows.

struct Node
{
    count: u64
}

struct Row
{
    #[Swag.View]
    node: maybe *Node
}

struct Table
{
    first:  Row
    second: Row
}

struct Entry
{
    #[Swag.View]
    row: maybe *Row
}

struct Pair
{
    #[Swag.View]
    left: maybe *Row
    #[Swag.View]
    right: maybe *Row
}

struct Large
{
    using base: Row
    other:      Row
}

struct Sizes
{
    #[Swag.View]
    small: maybe *Row
    #[Swag.View]
    large: maybe *Large
}

func nodeOf(entry: Entry)->maybe *Node
    where result from entry
{
    let row = entry.row
    return row ? row.node : null
}

func nodeAt(place: *maybe *Row)->maybe *Node
    where result from place
{
    let row = deref place
    return row ? row.node : null
}

func rightNode(pair: Pair)->maybe *Node
    where result from pair
{
    let row = pair.right
    return row ? row.node : null
}

func otherNode(sizes: Sizes)->maybe *Node
    where result from sizes
{
    let row = sizes.large
    return row ? row.other.node : null
}

func firstPart()->u64
{
    var table: Table
    var kept:  maybe *Node = null
    if true
    {
        var node: Node
        table.first.node = ref node
        kept = nodeOf({ref table.first})
    }

    return kept ? kept.count : 0     // swc-expected-error {{strict_err_ended_view}}
}

func secondPart()->u64
{
    var table: Table
    var kept:  maybe *Node = null
    if true
    {
        var node: Node
        table.second.node = ref node
        kept = nodeOf({ref table.second})
    }

    return kept ? kept.count : 0     // swc-expected-error {{strict_err_ended_view}}
}

// The same with the address of a variable that has the address.
func byPlace()->u64
{
    var table: Table
    var row:   maybe *Row  = null
    var kept:  maybe *Node = null
    if true
    {
        var node: Node
        table.second.node = ref node
        row  = ref table.second
        kept = nodeAt(ref row)
    }

    return kept ? kept.count : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Two addresses in one object.
func twoParts()->u64
{
    var table: Table
    var kept:  maybe *Node = null
    if true
    {
        var node: Node
        table.second.node = ref node
        kept = rightNode({ref table.first, ref table.second})
    }

    return kept ? kept.count : 0     // swc-expected-error {{strict_err_ended_view}}
}

// The two addresses are the same, and the first one has a smaller type.
func twoTypes()->u64
{
    var large: Large
    var kept:  maybe *Node = null
    if true
    {
        var node: Node
        large.other.node = ref node
        kept = otherNode({ref large.base, ref large})
    }

    return kept ? kept.count : 0     // swc-expected-error {{strict_err_ended_view}}
}

// A call gives the address of the part.
func rowOf(entry: Entry)->maybe *Row
    where result from entry => entry.row

func partByACall()->u64
{
    var table: Table
    var row:   maybe *Row = null
    if true
    {
        var node: Node
        table.second.node = ref node
        row = rowOf({ref table.second})
    }

    let kept = row ? row.node : null     // swc-expected-error {{strict_err_ended_view}}
    return kept ? kept.count : 0
}
