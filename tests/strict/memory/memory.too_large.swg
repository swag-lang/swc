#global #[Swag.StrictSafety]
#global private
using Core

// The work of the checker follows the size of the function. Where the types lead to many more places than this, the function is
// refused, and nothing else is told of it. An address without a type of its own is what keeps the places of one type apart.

struct Node0
{
    id: u32
    #[Swag.View]
    links: {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0, i: maybe *void}
}

struct Node1
{
    id: u32
    #[Swag.View]
    links: {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0, i: maybe *void}
}

struct Node2
{
    id: u32
    #[Swag.View]
    links: {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0, i: maybe *void}
}

struct Node3
{
    id: u32
    #[Swag.View]
    links: {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0, i: maybe *void}
}

struct Node4
{
    id: u32
    #[Swag.View]
    links: {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0, i: maybe *void}
}

struct Node5
{
    id: u32
    #[Swag.View]
    links: {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0, i: maybe *void}
}

struct Node6
{
    id: u32
    #[Swag.View]
    links: {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0, i: maybe *void}
}

struct Node7
{
    id: u32
    #[Swag.View]
    links: {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0, i: maybe *void}
}

func tie(first, second: *Node0)
    where first keeps second
{
    first.links.a = second.links.a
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
    var node8 = Node0{id: 8}
    var node9 = Node0{id: 9}
    var node10 = Node0{id: 10}
    var node11 = Node0{id: 11}
    var node12 = Node0{id: 12}
    var node13 = Node0{id: 13}
    var node14 = Node0{id: 14}
    var node15 = Node0{id: 15}
    var node16 = Node0{id: 16}
    var node17 = Node0{id: 17}
    var node18 = Node0{id: 18}
    var node19 = Node0{id: 19}
    var node20 = Node0{id: 20}
    var node21 = Node0{id: 21}
    var node22 = Node0{id: 22}
    var node23 = Node0{id: 23}
    tie(ref node0, ref node1)
    tie(ref node1, ref node2)
    tie(ref node2, ref node3)
    tie(ref node3, ref node4)
    tie(ref node4, ref node5)
    tie(ref node5, ref node6)
    tie(ref node6, ref node7)
    tie(ref node7, ref node8)
    tie(ref node8, ref node9)
    tie(ref node9, ref node10)
    tie(ref node10, ref node11)
    tie(ref node11, ref node12)
    tie(ref node12, ref node13)
    tie(ref node13, ref node14)
    tie(ref node14, ref node15)
    tie(ref node15, ref node16)
    tie(ref node16, ref node17)
    tie(ref node17, ref node18)
    tie(ref node18, ref node19)
    tie(ref node19, ref node20)
    tie(ref node20, ref node21)
    tie(ref node21, ref node22)
    tie(ref node22, ref node23)
    tie(ref node23, ref node0)
}

// Right: the same types, and few places.
func tiesTwo()->u32
{
    var first  = Node0{id: 1}
    var second = Node0{id: 2}
    first.links.a = second.links.a
    return first.id + second.id
}
