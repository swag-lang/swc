#global #[Swag.StrictSafety]
#global private
using Core

// A field that can show a part of its own object is only known once the whole source is read. Then the functions that took it as showing
// something else are judged again, from the places that they had. These have many of them.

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

// Four nodes, tied to each other and to another one. Each call has nodes of its own.
#[Swag.Macro]
func tieFour(last: *Node0)
{
    var node0 = Node0{id: 0}
    var node1 = Node0{id: 1}
    var node2 = Node0{id: 2}
    var node3 = Node0{id: 3}
    tie(ref node0, ref node1)
    tie(ref node1, ref node2)
    tie(ref node2, ref node3)
    tie(ref node3, ref node0)
    tie(ref node1, last)
}

#[Swag.Macro]
func tieSixteen(last: *Node0)
{
    tieFour(last)
    tieFour(last)
    tieFour(last)
    tieFour(last)
}

struct Page
{
    bytes: Array!{u8}

    #[Swag.View]
    head: maybe *u8
}

impl Page
{
    // Wrong: `mark` lets the field show a byte of the page, and nothing before it says so.
    mtd grows()
        where ends .bytes
    {
        var node = Node0{id: 0}
        tieSixteen(ref node)
        .bytes.add(1)     // swc-expected-error {{strict_err_ended_view}}
    }

    // Right: the field shows nothing any more.
    mtd growsAndClears()
        where ends .bytes
    {
        var node = Node0{id: 0}
        tieSixteen(ref node)
        .bytes.add(1)
        .head = null
    }

    mtd mark()
    {
        .head = ref .bytes[0]
    }
}
