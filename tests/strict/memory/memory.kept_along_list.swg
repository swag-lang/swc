#global #[Swag.StrictSafety]
#global private
using Core

// A private function follows a list to its end: its callers know that the view can be any node of it, and not only the first one.

struct Node
{
    #[Swag.View]
    next:  maybe *Node
    name:  String
    value: s32
}

struct Walk
{
    #[Swag.View]
    first: maybe *Node
    #[Swag.View]
    last: maybe *Node
    #[Swag.View]
    value: maybe *s32
}

func reaches(walk: *Walk)
{
    var node = walk.first
    while node
    {
        walk.last = node
        node      = node.next
    }
}

func reachesValue(walk: *Walk)
{
    var node = walk.first
    while node
    {
        walk.value = ref node.value
        node       = node.next
    }
}

func readsLast()->s32
{
    var first: Node
    var walk = Walk{first: ref first}
    if true
    {
        var node: Node
        first.next = ref node
        reaches(ref walk)
        first.next = null
    }

    let last = walk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

func readsLastValue()->s32
{
    var first: Node
    var walk = Walk{first: ref first}
    if true
    {
        var node: Node
        first.next = ref node
        reachesValue(ref walk)
        first.next = null
    }

    let last = walk.value     // swc-expected-error {{strict_err_ended_view}}
    return last ? deref last : 0
}

// Right: both nodes live as long as the walk.
func readsBoth()->s32
{
    var first, second: Node
    first.next = ref second
    var walk = Walk{first: ref first}
    reaches(ref walk)
    let last = walk.last
    return last ? last.value : 0
}
