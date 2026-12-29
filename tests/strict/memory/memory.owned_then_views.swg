#global #[Swag.StrictSafety]
#global private
using Core

// Several owned arrays and a view of each are made in two loops: an assignment ends what the array had, so that every array is filled before
// the first view of one is taken.

struct Part
{
    #[Swag.View]
    values: maybe [..] const u32
}

func made()->Array!{u32}
{
    var result: Array!{u32}
    result.add(1)
    return #move result
}

func first(parts: [..] const Part)->u32
{
    if let values = parts[0].values
    {
        if values.count != 0
        {
            return values[0]
        }
    }

    return 0
}

// Right.
internal func twoLoops()->u32
{
    var owned: [4] Array!{u32}
    var parts: [4] Part
    for i in 4
    {
        owned[i] = made()
    }

    for i in 4
    {
        parts[i].values = owned[i].toSlice()
    }

    return first(parts)
}

// Wrong: the arrays are filled again while the views show them.
internal func filledAgain()->u32
{
    var owned: [4] Array!{u32}
    var parts: [4] Part
    for i in 4
    {
        parts[i].values = owned[i].toSlice()
    }

    for i in 4
    {
        owned[i] = made()
    }

    return first(parts)     // swc-expected-error {{strict_err_ended_view}}
}
