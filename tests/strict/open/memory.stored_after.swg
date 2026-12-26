#global #[Swag.StrictSafety]
#global private
using Core

// Right code that is refused: a call ends what a variable of the program shows, before the function stores its new object there.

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

internal func beforeTheStore()->u64
{
    let box = Memory.new!{Box}()
    box.items.add(1)
    if box.items.count == 0
    {
        return 0
    }

    let first = ref box.items[0]
    resetGlobal()
    let result = deref first
    g_Box = box
    return result
}
