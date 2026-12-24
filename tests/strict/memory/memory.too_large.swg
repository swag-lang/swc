#global #[Swag.StrictSafety]
#global private
using Core

// The work of the checker follows the size of the function. Where the types lead to many more places than this, the function is
// refused, and nothing else is told of it. An address without a type of its own is what keeps the places of one type apart.

struct Links
{
    #[Swag.View]
    nodes: {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0}
}

struct Node0
{
    id: u32
    p, q, r, s, t, u, v: Links
    #[Swag.View]
    other: maybe *void
}

struct Node1
{
    id: u32
    p, q, r, s, t, u, v: Links
    #[Swag.View]
    other: maybe *void
}

struct Node2
{
    id: u32
    p, q, r, s, t, u, v: Links
    #[Swag.View]
    other: maybe *void
}

struct Node3
{
    id: u32
    p, q, r, s, t, u, v: Links
    #[Swag.View]
    other: maybe *void
}

struct Node4
{
    id: u32
    p, q, r, s, t, u, v: Links
    #[Swag.View]
    other: maybe *void
}

struct Node5
{
    id: u32
    p, q, r, s, t, u, v: Links
    #[Swag.View]
    other: maybe *void
}

struct Node6
{
    id: u32
    p, q, r, s, t, u, v: Links
    #[Swag.View]
    other: maybe *void
}

struct Node7
{
    id: u32
    p, q, r, s, t, u, v: Links
    #[Swag.View]
    other: maybe *void
}

func tie(first, second: *Node0)
    where first keeps second
{
    first.p.nodes.a = second.p.nodes.a
}

func tiesAll()     // swc-expected-error {{strict_err_function_too_large}}
{
    var node0 = Node0{id: 0}
    var node1 = Node0{id: 1}
    var node2 = Node0{id: 2}
    var node3 = Node0{id: 3}
    var node4 = Node0{id: 4}
    var node5 = Node0{id: 5}
    var node6 = Node0{id: 6}
    var node7 = Node0{id: 7}
    tie(ref node0, ref node1)
    tie(ref node1, ref node2)
    tie(ref node2, ref node3)
    tie(ref node3, ref node4)
    tie(ref node4, ref node5)
    tie(ref node5, ref node6)
    tie(ref node6, ref node7)
    tie(ref node7, ref node0)
}

// Right: the same types, and few places.
func tiesTwo()->u32
{
    var first  = Node0{id: 1}
    var second = Node0{id: 2}
    first.p.nodes.a = second.p.nodes.a
    return first.id + second.id
}
