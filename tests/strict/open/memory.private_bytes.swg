#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a private function without clause gives the bytes of the numbers that an object owns. Its caller sees their end
// when it reads the view itself, but not when it gives the view to another function, nor when the function stored the view.

struct Keeper
{
    #[Swag.View]
    bytes: maybe [..] const u8
}

// As `Array.toSlice` of `core`: the clause names the object, and not the field that owns the numbers.
func numbersOf(list: *Array!{u64})->[..] const u64
    where result from list => list.toSlice()

func bytesOf(list: *Array!{u64})->[..] const u8 => cast([..] const u8, numbersOf(list))

func keep(keeper: *Keeper, list: *Array!{u64})
{
    keeper.bytes = cast([..] const u8, numbersOf(list))
}

func firstOf(bytes: [..] const u8)->u8 => bytes.count != 0 ? bytes[0] : 0

func readsInCall()->u8
{
    var list: Array!{u64}
    list.add(5)
    let bytes = bytesOf(ref list)
    list.clear()
    return firstOf(bytes)     // swc-expected-error {{strict_err_ended_view}}
}

func readsStored()->u8
{
    var list:   Array!{u64}
    var keeper: Keeper
    keep(ref keeper, ref list)
    list.clear()
    let bytes = keeper.bytes     // swc-expected-error {{strict_err_ended_view}}
    return bytes ? firstOf(bytes) : 0
}

// Refused today.
func readsByName()->u8
{
    var list: Array!{u64}
    list.add(5)
    let bytes = bytesOf(ref list)
    list.clear()
    return bytes.count != 0 ? bytes[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}
