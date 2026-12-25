#global private
#global #[Swag.StrictSafety]
using Core

// An address without a type shows nothing: it can be kept after the end of what is there. Each way to make something of it again is an
// operation that only trusted code can do.

struct Item
{
    name: String
}

interface IText
{
    mtd const size()->u64;
}

impl IText for Item
{
    mtd const impl size()->u64 => .name.length
}

struct Holder
{
    held: maybe *void
}

func use(value: u8) { discard value }

func byCast(held: *void)
{
    discard cast(*Item, held)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func byRefCast(held: *void)
{
    discard deref cast(*const u32, held)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func bySlice(held: *void)
{
    discard Swag.makeSlice(held, 4)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func byNumber(held: *void)
{
    discard cast(*Item, cast(u64, held))     // swc-expected-error {{strict_err_untrusted_operation}}
}

func byInterface(held: *void)
{
    discard Swag.makeInterface(held, #type Item, IText)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func byAny(held: *void)
{
    discard Swag.makeAny(held, #type Item)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func typed!{T}(held: *void)->*T => cast(*T, held)     // swc-expected-error {{strict_err_untrusted_operation}}

func byGeneric(held: *void)
{
    discard typed!{Item}(held)
}

func byRead(held: *void)
{
    var into: u64
    Swag.memcpy(ref into, held, 8)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func byField(holder: *Holder)
{
    var typedOne: maybe *Item = null
    Swag.memcpy(ref typedOne, ref holder.held, 8)     // swc-expected-error {{strict_err_untrusted_operation}}
    if let one = typedOne { use(one.name.toString()[0]); }
}

#[Swag.Foreign("c", "touch", callconv: Swag.CallConv.C)]
func touch(held: *void)->*Item;

func byForeign(held: *void)
{
    discard touch(held)     // swc-expected-error {{strict_err_untrusted_operation}}
}

// The bytes of a block can be moved on, and not read.
func byBlock(held: *void)->u8
{
    let bytes = cast([*] u8, held)
    return bytes[0]     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Right: the holder keeps the address of something that ended.
func keepsTheAddress(holder: *Holder)
{
    var item = Item{String.from("ab")}
    holder.held = ref item
}

// A variable keeps what it was given, and tells its end.
func readsTheVariable()->bool
{
    var held: maybe *void = null
    scope
    {
        var item = Item{String.from("ab")}
        held = ref item
    }

    return held == null     // swc-expected-error {{strict_err_ended_view}}
}

// A function of a source that is not strict can do anything with the address.
func byOtherCode(holder: *Holder)
{
    if let held = holder.held
    {
        watchEnd(held, 1)     // swc-expected-error {{strict_err_untrusted_operation}}
    }
}
