#global #[Swag.StrictSafety]
#global private
using Core

// The bytes of numbers leave a function by a view of these numbers that it received, and not by an object that owns them: the caller would
// find no bytes in it.

struct Leaf
{
    items: Array!{u64}
    count: u64
}

struct Frame
{
    #[Swag.View]
    samples: [..] const u64
}

struct Keeper
{
    #[Swag.View]
    bytes: [..] const u8
}

internal func ofList(list: *Array!{u64})->[..] const u8
    where result from list => cast([..] const u8, list.toSlice())     // swc-expected-error {{strict_err_untrusted_operation}}

internal func ofLeaf(leaf: *Leaf)->[..] const u8
    where result from leaf => cast([..] const u8, leaf.items.toSlice())     // swc-expected-error {{strict_err_untrusted_operation}}

internal func ofField(leaf: *Leaf)->*const u8
    where result from leaf => cast(*const u8, ref leaf.count)     // swc-expected-error {{strict_err_untrusted_operation}}

internal func textOf(list: *Array!{u64})->string
    where result from list => cast(string, cast([..] const u8, list.toSlice()))     // swc-expected-error {{strict_err_untrusted_operation}}

internal func keep(keeper: *Keeper, list: *Array!{u64})
    where keeper keeps list
{
    keeper.bytes = cast([..] const u8, list.toSlice())     // swc-expected-error {{strict_err_untrusted_operation}}
}

internal func ofSlice(numbers: [..] const u64)->[..] const u8 => cast([..] const u8, numbers)

internal func ofFrame(frame: *Frame)->[..] const u8
    where result from frame.samples => cast([..] const u8, frame.samples)

internal func ofOne(number: *const u64)->*const u8 => cast(*const u8, number)

private func hidden(list: *Array!{u64})->[..] const u8 => cast([..] const u8, list.toSlice())

func clearedSlice()->u8
{
    var list: Array!{u64}
    list.add(5)
    let bytes = ofSlice(list.toSlice())
    list.clear()
    return bytes.count != 0 ? bytes[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

func clearedHidden()->u8
{
    var list: Array!{u64}
    list.add(5)
    let bytes = hidden(ref list)
    list.clear()
    return bytes.count != 0 ? bytes[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

func clearedFrame()->u8
{
    var list: Array!{u64}
    list.add(5)
    var frame = Frame{list.toSlice()}
    let bytes = ofFrame(ref frame)
    list.clear()
    return bytes.count != 0 ? bytes[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

func endedNumber()->u8
{
    let first = 1_u8
    var bytes: *const u8 = ref first
    if true
    {
        var number = 5_u64
        bytes = ofOne(ref number)
    }

    return deref bytes     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the view goes no further than its list.
func stillThere()->u8
{
    var list: Array!{u64}
    list.add(5)
    let bytes = ofSlice(list.toSlice())
    return bytes.count != 0 ? bytes[0] : 0
}
