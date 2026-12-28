#global #[Swag.StrictSafety]
#global private
using Core

// A field that can show a part of its own object is only known once the whole source is read. Then the functions that took it as showing
// something else are judged again, from the places that they had. These have many of them.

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

func tie(first, second: *Node0)
    where first keeps second
{
    first.p.nodes.a = second.p.nodes.a
}

// Four nodes, tied to each other and to another one. Each turn has a function: in one, the four nodes of the turn before are ended
// (`memory.tied_locals.swg` of `tests/strict/open`).
func tieFourFirst(last: *Node0)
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

func tieFourSecond(last: *Node0)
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

func tieFourThird(last: *Node0)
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

func tieFourFourth(last: *Node0)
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
    tieFourFirst(last)
    tieFourSecond(last)
    tieFourThird(last)
    tieFourFourth(last)
}

// Sixteen nodes that all live as long as the function that takes them.
#[Swag.Macro]
func tieAll(last: *Node0)
{
    var node0  = Node0{id: 0}
    var node1  = Node0{id: 1}
    var node2  = Node0{id: 2}
    var node3  = Node0{id: 3}
    var node4  = Node0{id: 4}
    var node5  = Node0{id: 5}
    var node6  = Node0{id: 6}
    var node7  = Node0{id: 7}
    var node8  = Node0{id: 8}
    var node9  = Node0{id: 9}
    var node10 = Node0{id: 10}
    var node11 = Node0{id: 11}
    var node12 = Node0{id: 12}
    var node13 = Node0{id: 13}
    var node14 = Node0{id: 14}
    var node15 = Node0{id: 15}
    tie(ref node0, ref node1)
    tie(ref node1, ref node2)
    tie(ref node2, ref node3)
    tie(ref node3, ref node0)
    tie(ref node4, ref node5)
    tie(ref node5, ref node6)
    tie(ref node6, ref node7)
    tie(ref node7, ref node4)
    tie(ref node8, ref node9)
    tie(ref node9, ref node10)
    tie(ref node10, ref node11)
    tie(ref node11, ref node8)
    tie(ref node12, ref node13)
    tie(ref node13, ref node14)
    tie(ref node14, ref node15)
    tie(ref node15, ref node12)
    tie(ref node1, last)
    tie(ref node5, last)
    tie(ref node9, last)
    tie(ref node13, last)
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

    // Wrong: the same with more places.
    mtd growsWithMore()
        where ends .bytes
    {
        var node = Node0{id: 0}
        tieAll(ref node)
        .bytes.add(1)     // swc-expected-error {{strict_err_ended_view}}
    }

    // Right: the same with more places.
    mtd growsWithMoreAndClears()
        where ends .bytes
    {
        var node = Node0{id: 0}
        tieAll(ref node)
        .bytes.add(1)
        .head = null
    }

    mtd mark()
    {
        .head = ref .bytes[0]
    }
}
