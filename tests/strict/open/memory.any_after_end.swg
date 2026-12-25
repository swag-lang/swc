#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a variable of type `any` shows an object, the object ends, and the address is taken out of the variable after this.

struct Leaf
{
    items: Array!{u64}
    count: u64
}

func afterClear()->u64
{
    var list: Array!{Leaf}
    list.add({count: 1})
    if list.count == 0
    {
        return 0
    }

    let kept: any = ref list[0]
    list.clear()
    let leaf = assume cast(*const Leaf, kept)     // swc-expected-error {{strict_err_ended_view}}
    return leaf.count
}

// The same with a slice.
func afterClearOfSlice()->u64
{
    var list: Array!{u64}
    list.add(1)
    let kept: any = list.toSlice()
    list.clear()
    let slice = assume cast([..] const u64, kept)     // swc-expected-error {{strict_err_ended_view}}
    return slice.count
}

// Refused today: the address is taken before the end.
func takenBefore()->u64
{
    var list: Array!{Leaf}
    list.add({count: 1})
    if list.count == 0
    {
        return 0
    }

    let kept: any = ref list[0]
    let leaf = assume cast(*const Leaf, kept)
    list.clear()
    return leaf.count     // swc-expected-error {{strict_err_ended_view}}
}
