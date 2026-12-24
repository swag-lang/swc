#global #[Swag.StrictSafety]
#global private
using Core

// An owner on the heap: what it has ends with it.

struct Node
{
    value: u32
    next:  Own!{Node}
}

func ownedByABlock()
{
    var shown: maybe *const Node
    scope
    {
        let node = Own!{Node}.create(Node{value: 1})
        shown = node.get()
    }

    discard shown!.value     // swc-expected-error {{strict_err_ended_view}}
}

func ownedByAnother()
{
    var first = Own!{Node}.create(Node{value: 1})
    first.getMutable().next = Own!{Node}.create(Node{value: 2})
    let second = first.get().next.get()
    first.getMutable().next = Own!{Node}{}
    discard second.value     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the object keeps its address when the owner moves to another variable, but the view ends all the same.
func takenAgain()
{
    var first  = Own!{Node}.create(Node{value: 1})
    var second = #move first
    discard second.get().value
}

// Right: walking down a list that nothing changes.
func walks(head: *const Node)->u32
{
    var total = 0_u32
    var node  = head
    for
    {
        total += node.value
        if node.next.isEmpty()
        {
            return total
        }

        node = node.next.get()
    }
}
