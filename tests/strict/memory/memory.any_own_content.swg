#global #[Swag.StrictSafety]
#global private
using Core

// Nobody releases a variable of the function, but a call that says `ends any` can end what such an object owns there.

struct Node
{
    items: Array!{u64}
    #[Swag.View]
    next: maybe *Node
}

func endSaid(node: *Node)
    where ends any Node
{
    node.items.clear()
}

func localSaid()->u64
{
    var a: Node
    a.items.add(1)
    let item = ref a.items[0]
    endSaid(ref a)
    return deref item     // swc-expected-error {{strict_err_ended_view}}
}

// The clause tells no object from another one.
func apart()->u64
{
    var a, b: Node
    a.items.add(1)
    let item = ref a.items[0]
    endSaid(ref b)
    return deref item     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the variable itself stays.
func storageStays()->u64
{
    var a: Node
    let view = ref a
    endSaid(ref a)
    return view.items.count
}
