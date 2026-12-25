#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: an object of the heap goes in a variable of the program, and its storage ends by this variable while a local view
// of it is still used.

struct Leaf
{
    items: Array!{u64}
}

tls var g_Leaf: maybe *Leaf = null

internal func byTheVariable()->u64
{
    let leaf = Memory.new!{Leaf}()
    leaf.items.add(1)
    g_Leaf = leaf
    if leaf.items.count == 0
    {
        return 0
    }

    let first = ref leaf.items[0]
    let same  = g_Leaf
    if same
    {
        same.items.clear()
    }

    return deref first     // swc-expected-error {{strict_err_ended_view}}
}

// The list of a hidden field, which a function of the module ends without a clause.
struct Box
{
    private items: Array!{u64}
}

impl Box
{
    internal mtd reset()
    {
        .items.clear()
    }
}

tls var g_Box: maybe *Box = null

func resetGlobal()
{
    let box = g_Box
    if box
    {
        box.reset()
    }
}

internal func byAFunction()->u64
{
    let box = Memory.new!{Box}()
    g_Box = box
    box.items.add(1)
    if box.items.count == 0
    {
        return 0
    }

    let first = ref box.items[0]
    resetGlobal()
    return deref first     // swc-expected-error {{strict_err_ended_view}}
}
