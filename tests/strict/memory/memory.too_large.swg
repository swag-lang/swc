#global #[Swag.StrictSafety]
#global private
using Core

// The work of the checker follows the size of the function. Where the types lead to many more places than this, the function is
// refused, and nothing else is told of it. An address without a type of its own is what keeps the places of one type apart.

struct Links
{
    #[Swag.View]
    nodes: struct {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0}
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

// The links are no node, so that the clause means the nodes that they show.
func tie(first: *Node0, links: *Links)
    where first keeps links
{
    first.p.nodes.a = links.nodes.a
}

// Four nodes, tied to each other and to another one. Each call has nodes of its own.
#[Swag.Macro]
func tieFour(last: *Node0)
{
    var node0 = Node0{id: 0}
    var node1 = Node0{id: 1}
    var node2 = Node0{id: 2}
    var node3 = Node0{id: 3}
    tie(ref node0, ref node1.p)
    tie(ref node1, ref node2.p)
    tie(ref node2, ref node3.p)
    tie(ref node3, ref node0.p)
    tie(ref node1, ref last.p)
}

#[Swag.Macro]
func tieSixteen(last: *Node0)
{
    tieFour(last)
    tieFour(last)
    tieFour(last)
    tieFour(last)
}

#[Swag.Macro]
func tieMany(last: *Node0)
{
    tieSixteen(last)
    tieSixteen(last)
    tieSixteen(last)
    tieSixteen(last)
    tieSixteen(last)
    tieSixteen(last)
    tieSixteen(last)
    tieSixteen(last)
}

func tiesAll()     // swc-expected-error {{strict_err_function_too_large}}
{
    var node = Node0{id: 0}
    tieMany(ref node)
    tieMany(ref node)
}

// Right: some of them.
func tiesSome()
{
    var node = Node0{id: 0}
    tieSixteen(ref node)
}

// Right: the same types, and few places.
func tiesTwo()->u32
{
    var first  = Node0{id: 1}
    var second = Node0{id: 2}
    first.p.nodes.a = second.p.nodes.a
    return first.id + second.id
}
