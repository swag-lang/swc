#global #[Swag.StrictSafety]
#global private
using Core

// A private function ends something in the object that a field of its parameter shows, and gives this field another object: its caller knows
// which one ends, even when both are linked in a circle.

struct Node
{
    items: Array!{u64}
    #[Swag.View]
    next: maybe *Node
    #[Swag.View]
    prev: maybe *Node
}

func endSecond(node: *Node, other: *Node)
{
    let old = node.next
    if old
    {
        old.items.clear()
    }

    node.next  = other
    other.prev = node
}

func endAfter(node: *Node, other: *Node)
{
    node.next  = other
    other.prev = node
    let old = node.next
    if old
    {
        old.items.clear()
    }
}

func endMoved(node: *Node)
{
    let one = node.next
    if one
    {
        node.next = one.next
        one.prev  = node     // swc-expected-error {{strict_err_escaping_view}}
    }

    let old = node.next
    if old
    {
        old.items.clear()
    }
}

func endThrough(node: *Node, other: *Node)
{
    endSecond(node, other)     // swc-expected-error {{strict_err_escaping_view}}
}

func readFormer()->u64
{
    var a, b, c: Node
    a.next = ref b
    b.items.add(1)
    let item = ref b.items[0]
    endSecond(ref a, ref c)     // swc-expected-error {{strict_err_shared_argument}}
    return deref item           // swc-expected-error {{strict_err_ended_view}}
}

func readGiven()->u64
{
    var a, b, c: Node
    a.next = ref b
    c.items.add(1)
    let item = ref c.items[0]
    endAfter(ref a, ref c)
    return deref item     // swc-expected-error {{strict_err_ended_view}}
}

func readMoved()->u64
{
    var a, b, c: Node
    a.next = ref b
    b.next = ref c
    c.items.add(1)
    let item = ref c.items[0]
    endMoved(ref a)
    return deref item     // swc-expected-error {{strict_err_ended_view}}
}

func readThrough()->u64
{
    var a, b, c: Node
    a.next = ref b
    b.items.add(1)
    let item = ref b.items[0]
    endThrough(ref a, ref c)     // swc-expected-error {{strict_err_shared_argument}}
    return deref item            // swc-expected-error {{strict_err_ended_view}}
}

func readUnrelated()->u64
{
    var a, b, c, d: Node
    a.next = ref b
    c.next = ref d
    d.items.add(1)
    let item = ref d.items[0]
    endThrough(ref a, ref c)
    return deref item
}

func readOther(node, other: *Node)->u64
{
    if other.items.count == 0
    {
        return 0
    }

    let item = ref other.items[0]
    endAfter(node, other)     // swc-expected-error {{strict_err_escaping_view}}
    return deref item         // swc-expected-error {{strict_err_ended_view}}
}

func readField(node: *Node, other: *Node)->u64
{
    let next = node.next
    if not next or next.items.count == 0
    {
        return 0
    }

    let item = ref next.items[0]
    endThrough(node, other)     // swc-expected-error {{strict_err_escaping_view}} swc-expected-error {{strict_err_shared_argument}}
    return deref item           // swc-expected-error {{strict_err_ended_view}}
}
