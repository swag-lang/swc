#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a private function without clause stores the bytes of the numbers that a list owns, and it is called by another
// private function. The caller of the second one does not see that the end of the list ends the bytes.

struct Keeper
{
    #[Swag.View]
    bytes: maybe [..] const u8
}

// As `Array.toSlice` of `core`: the clause names the object, and not the field that owns the numbers.
func numbersOf(list: *Array!{u64})->[..] const u64
    where result from list => list.toSlice()

func keep(keeper: *Keeper, list: *Array!{u64})
{
    keeper.bytes = cast([..] const u8, numbersOf(list))
}

func keepByCall(keeper: *Keeper, list: *Array!{u64})
{
    keep(keeper, list)
}

func afterOneCall()->u8
{
    var list:   Array!{u64}
    var keeper: Keeper
    keep(ref keeper, ref list)
    list.clear()
    let bytes = keeper.bytes     // swc-expected-error {{strict_err_ended_view}}
    return bytes ? (bytes.count != 0 ? bytes[0] : 0) : 0
}

func afterTwoCalls()->u8
{
    var list:   Array!{u64}
    var keeper: Keeper
    keepByCall(ref keeper, ref list)
    list.clear()
    let bytes = keeper.bytes     // swc-expected-error {{strict_err_ended_view}}
    return bytes ? (bytes.count != 0 ? bytes[0] : 0) : 0
}
