#global #[Swag.StrictSafety]
#global private
using Core

// A cast reads the address that a variable of type `any` shows: the object must not have ended before.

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

// The address is taken before the end.
func takenBefore()->u64
{
    var list: Array!{Leaf}
    list.add({count: 1})
    if list.count == 0
    {
        return 0
    }

    let kept: any = ref list[0]
    let leaf      = assume cast(*const Leaf, kept)
    list.clear()
    return leaf.count     // swc-expected-error {{strict_err_ended_view}}
}

// A test of the type and a value given to a call.
func testsAfter()->bool
{
    var list: Array!{Leaf}
    list.add({count: 1})
    if list.count == 0
    {
        return false
    }

    let kept: any = ref list[0]
    list.clear()
    return kept is *const Leaf     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the variable shows a copy of a number, and an object that nothing ended.
func showsWhatStays()->u64
{
    var list: Array!{u64}
    list.add(1)
    let number: any = list.count
    var leaf        = Leaf{count: 2}
    let kept:   any = ref leaf
    list.clear()
    return (assume cast(u64, number)) + (assume cast(*const Leaf, kept)).count
}

struct Pair
{
    shown: [..] const u64
    count: u64
}

// Right: the first field of the value is not good any more, and only the other one is read.
func readsTheOtherField()->u64
{
    var list: Array!{u64}
    list.add(1)
    let pair      = Pair{shown: list.toSlice(), count: 3}
    let kept: any = pair
    list.clear()
    return (assume cast(Pair, kept)).count
}

// Right: the variable takes another object after the end.
func takesAnother()->u64
{
    var list: Array!{Leaf}
    list.add({count: 1})
    if list.count == 0
    {
        return 0
    }

    var kept: any = ref list[0]
    list.clear()
    var leaf = Leaf{count: 2}
    kept = ref leaf
    return (assume cast(*const Leaf, kept)).count
}

// Right: a slice of what stays, after the end of another list.
func showsAnotherSlice()->u64
{
    var list: Array!{u64}
    list.add(1)
    var other: Array!{u64}
    other.add(1)
    let kept: any = other.toSlice()
    list.clear()
    return (assume cast([..] const u64, kept)).count
}
