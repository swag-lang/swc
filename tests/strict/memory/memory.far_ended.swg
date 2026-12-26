#global #[Swag.StrictSafety]
#global private
using Core

// The end of an object two fields away, that a function says or that the comparison finds in a private one.

struct Node
{
    items: Array!{u64}
    #[Swag.View]
    next: maybe *Node
    #[Swag.View]
    prev: maybe *Node
}

func endThird(node: *Node)
    where ends node.next.next
{
    if let one = node.next
    {
        if let two = one.next
        {
            two.items.clear()
        }
    }
}

func endAgain(node: *Node)
{
    if let one = node.next
    {
        one.prev = node     // swc-expected-error {{strict_err_escaping_view}}
    }

    endThird(node)
}

func third(node: *Node)->u64
{
    let one = node.next
    let two = one ? one.next : null
    if not two or two.items.count == 0
    {
        return 0
    }

    let item = ref two.items[0]
    endThird(node)
    return deref item     // swc-expected-error {{strict_err_ended_view}}
}

func thirdAgain(node: *Node)->u64
{
    let one = node.next
    let two = one ? one.next : null
    if not two or two.items.count == 0
    {
        return 0
    }

    let item = ref two.items[0]
    endAgain(node)
    return deref item     // swc-expected-error {{strict_err_ended_view}}
}

func localAgain()->u64
{
    var a, b, c: Node
    a.next = ref b
    b.next = ref c
    c.items.add(1)
    let item = ref c.items[0]
    endAgain(ref a)
    return deref item     // swc-expected-error {{strict_err_ended_view}}
}
