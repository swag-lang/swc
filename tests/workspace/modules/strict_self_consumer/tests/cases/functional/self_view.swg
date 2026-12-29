#global #[Swag.StrictSafety]
#global private
using Core, StrictSelfProvider

// Whether a field of an imported struct shows a part of its own object is known from what the functions of its module store.

// Right: no function gives 'input' of a holder a view of the holder, so that its end leaves the bytes of the caller.
func keepsThenDrops(source: [..] const u8)->u8
{
    if true
    {
        var holder: Holder
        holder.set(source)
    }

    return source[0]
}

// Wrong: 'loop' gives 'input' a view of the list, which ends when the list grows.
func readsAfterTheEnd()->u8
{
    var looper: Looper
    looper.loop()
    let shown = looper.shown()
    looper.grow()
    return shown[0]     // swc-expected-error {{strict_err_ended_view}}
}

#test
{
    let bytes: [1] u8 = [4]
    Swag.require(keepsThenDrops(bytes) == 4)
}
