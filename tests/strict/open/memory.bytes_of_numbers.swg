#global #[Swag.StrictSafety]
#global private
using Core

// The bytes of numbers can be read without trusted code. The result of a call that gives them shows the numbers, but the checker looks for
// something of the type of the bytes in the argument, and finds nothing.

func bytesOf(numbers: *Array!{u64})->[..] const u8
    where result from numbers => cast([..] const u8, numbers.toSlice())

func afterTheEnd()->u8
{
    var numbers: Array!{u64}
    numbers.add(5)
    let bytes = bytesOf(ref numbers)
    numbers.clear()
    return bytes.count != 0 ? bytes[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}
