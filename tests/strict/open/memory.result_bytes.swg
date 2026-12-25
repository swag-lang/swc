#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: the result shows what `list` owns as another type, and the caller finds no storage of this type in it.

func bytesOf(list: *Array!{u64})->[..] const u8
    where result from list
{
    return cast([..] const u8, list.toSlice())
}

func endedList()->u64
{
    var bytes: [..] const u8 = "ab"
    if true
    {
        var list: Array!{u64}
        list.add(5)
        bytes = bytesOf(ref list)
    }

    return bytes.count != 0 ? cast(u64, bytes[0]) : 0     // swc-expected-error {{strict_err_ended_view}}
}

func clearedList()->u64
{
    var list: Array!{u64}
    list.add(5)
    let bytes = bytesOf(ref list)
    list.clear()
    return bytes.count != 0 ? cast(u64, bytes[0]) : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the view goes no further than its list.
func stillThere()->u64
{
    var list: Array!{u64}
    list.add(5)
    let bytes = bytesOf(ref list)
    return bytes.count != 0 ? cast(u64, bytes[0]) : 0
}
