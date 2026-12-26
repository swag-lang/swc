#global #[Swag.StrictSafety]
#global private
using Core

// A private function follows a chain and ends something in its objects: what its caller has from any of them can be ended, not only what it has
// from the first one.

struct Node
{
    items: Array!{u64}
    #[Swag.View]
    next: maybe *Node
}

func endAll(node: *Node)
{
    var one = node.next
    while one
    {
        one.items.clear()
        one = one.next
    }
}

func endFromTheFirst(node: *Node)
{
    var one: maybe *Node = node
    while one
    {
        one.items.clear()
        one = one.next
    }
}

func endFirst(node: *Node)
{
    node.items.clear()
}

func readFar(node: *Node)->u64
{
    let one = node.next
    let two = one ? one.next : null
    if not two or two.items.count == 0
    {
        return 0
    }

    let first = ref two.items[0]
    endAll(node)
    return deref first     // swc-expected-error {{strict_err_ended_view}}
}

func readNext(node: *Node)->u64
{
    let one = node.next
    if not one or one.items.count == 0
    {
        return 0
    }

    let first = ref one.items[0]
    endFromTheFirst(node)
    return deref first     // swc-expected-error {{strict_err_ended_view}}
}

func readLocal()->u64
{
    var first, second, third: Node
    second.next = ref third
    first.next  = ref second
    third.items.add(1)
    let item = ref third.items[0]
    endFromTheFirst(ref first)
    return deref item     // swc-expected-error {{strict_err_ended_view}}
}

// What is known of the chain is the type of its objects: the items of any of them can end.
func readOther()->u64
{
    var first, second, other: Node
    first.next = ref second
    other.items.add(1)
    let item = ref other.items[0]
    endFromTheFirst(ref first)
    return deref item     // swc-expected-error {{strict_err_ended_view}}
}

func readBeside()->u64
{
    var first, second: Node
    first.next = ref second
    second.items.add(1)
    let item = ref second.items[0]
    endFirst(ref first)
    return deref item
}
