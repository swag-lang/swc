#global #[Swag.StrictSafety]
#global private
using Core

// A global end cannot reach a local object until the object is stored where that call can find it.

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
    where ends g_Box.items
{
    let box = g_Box
    if box
    {
        box.reset()
    }
}

// Wrong: publishing the object first lets the call end its buffer.
func afterTheStore()->u64
{
    let box = Memory.new!{Box}()
    box.items.add(1)
    let first = ref box.items[0]
    g_Box = box
    resetGlobal()
    return deref first     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the store can precede the call on one branch.
func afterAChoice(publish: bool)->u64
{
    let box = Memory.new!{Box}()
    box.items.add(1)
    let first = ref box.items[0]
    if publish
    {
        g_Box = box
    }

    resetGlobal()
    let result = deref first     // swc-expected-error {{strict_err_ended_view}}
    g_Box = box
    return result
}

// Wrong: a store on the previous turn also makes the object reachable.
func afterATurn(count: u64)->u64
{
    let box = Memory.new!{Box}()
    box.items.add(1)
    let first = ref box.items[0]
    var result: u64
    for _ in count
    {
        resetGlobal()
        result += deref first     // swc-expected-error {{strict_err_ended_view}}
        g_Box = box
    }

    return result
}

func publishBox(box: *Box)
{
    g_Box = box
}

// Wrong: another call already stored the same object before the explicit store.
func afterAnotherCall()->u64
{
    let box = Memory.new!{Box}()
    box.items.add(1)
    let first = ref box.items[0]
    publishBox(box)
    resetGlobal()
    let result = deref first     // swc-expected-error {{strict_err_ended_view}}
    g_Box = box
    return result
}

// Right: the global can reach the new object only after the call.
internal func beforeTheStore()->u64
    where ends g_Box.items
{
    let box = Memory.new!{Box}()
    box.items.add(1)
    let first = ref box.items[0]
    resetGlobal()
    let result = deref first
    g_Box = box
    return result
}
