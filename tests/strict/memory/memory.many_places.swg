#global #[Swag.StrictSafety]
#global private
using Core

// The places of one type that nothing names count once, however many ways lead to them. So a function is accepted although its
// types lead to thousands of places.

struct Node0
{
    id: u32
    #[Swag.View]
    links: struct {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0}
}

struct Node1
{
    id: u32
    #[Swag.View]
    links: struct {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0}
}

struct Node2
{
    id: u32
    #[Swag.View]
    links: struct {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0}
}

struct Node3
{
    id: u32
    #[Swag.View]
    links: struct {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0}
}

struct Node4
{
    id: u32
    #[Swag.View]
    links: struct {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0}
}

struct Node5
{
    id: u32
    #[Swag.View]
    links: struct {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0}
}

struct Node6
{
    id: u32
    #[Swag.View]
    links: struct {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0}
}

struct Node7
{
    id: u32
    #[Swag.View]
    links: struct {a: maybe *Node1, b: maybe *Node2, c: maybe *Node3, d: maybe *Node4, e: maybe *Node5, f: maybe *Node6, g: maybe *Node7, h: maybe *Node0}
}

func tie(first, second: *Node0)
    where first keeps second
{
    first.links.a = second.links.a
}

func tiesAll()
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

func tiesEnded(hasSecond: bool)->bool
{
    var first = Node0{id: 1}
    if hasSecond
    {
        var second = Node0{id: 2}
        tie(ref first, ref second)
        first.links.h = ref second
    }

    return first.links.h != null     // swc-expected-error {{strict_err_ended_view}}
}
