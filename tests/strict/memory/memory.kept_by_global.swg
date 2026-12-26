#global #[Swag.StrictSafety]
#global private
using Core

// An object of the heap goes in a variable of the program, and its storage ends by this variable while a local view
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

// The same with a clause, that names the field behind the variable.
func resetNamed()
    where ends g_Box.items
{
    let box = g_Box
    if box
    {
        box.items.clear()
    }
}

internal func byAClause()->u64
    where ends g_Box.items
{
    let box = Memory.new!{Box}()
    g_Box = box
    box.items.add(1)
    if box.items.count == 0
    {
        return 0
    }

    let first = ref box.items[0]
    resetNamed()
    return deref first     // swc-expected-error {{strict_err_ended_view}}
}

// The clause can name the variable alone, for all that its object has.
func resetWhole()
    where ends g_Box
{
    let box = g_Box
    if box
    {
        box.items.clear()
    }
}

internal func byAWholeClause()->u64
    where ends g_Box
{
    let box = Memory.new!{Box}()
    g_Box = box
    box.items.add(1)
    if box.items.count == 0
    {
        return 0
    }

    let first = ref box.items[0]
    resetWhole()
    return deref first     // swc-expected-error {{strict_err_ended_view}}
}

// The variable is a struct that shows the object.
struct Desk
{
    #[Swag.View]
    box: maybe *Box
}

tls var g_Desk: Desk

func resetDesk()
{
    let box = g_Desk.box
    if box
    {
        box.reset()
    }
}

internal func byAField()->u64
{
    let box = Memory.new!{Box}()
    g_Desk.box = box
    box.items.add(1)
    if box.items.count == 0
    {
        return 0
    }

    let first = ref box.items[0]
    resetDesk()
    return deref first     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the function ends the list of the object of another variable.
internal func byAnotherVariable()->u64
{
    let leaf = Memory.new!{Leaf}()
    g_Leaf = leaf
    leaf.items.add(1)
    if leaf.items.count == 0
    {
        return 0
    }

    let first = ref leaf.items[0]
    resetDesk()
    return deref first
}

// Right: the view is made after the call.
internal func madeAfter()->u64
{
    let box = Memory.new!{Box}()
    g_Box = box
    resetGlobal()
    box.items.add(1)
    return box.items.count == 0 ? 0 : deref (ref box.items[0])
}

// Right: nothing gave the object to the variable.
internal func keptHere()->u64
{
    let box = Memory.new!{Box}()
    defer Memory.delete(box)
    box.items.add(1)
    if box.items.count == 0
    {
        return 0
    }

    let first = ref box.items[0]
    resetGlobal()
    return deref first
}
