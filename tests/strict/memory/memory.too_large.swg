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
    var first  = Node0{id: 1}
    var second = Node0{id: 2}
    var third  = Node0{id: 3}
    var last   = Node0{id: 4}
    tie(ref first, ref second)
    tie(ref second, ref third)
    tie(ref third, ref last)
    tie(ref last, ref first)
}

// Right: the same types, and few places.
func tiesTwo()->u32
{
    var first  = Node0{id: 1}
    var second = Node0{id: 2}
    first.links.a = second.links.a
    return first.id + second.id
}
