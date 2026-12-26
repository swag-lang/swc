#global private

alias ClosureNullary = func||()->s32

// A by-value capture is read-only unless the capture list says 'var'.
#test
{
    var counter = 0
    let bad: ClosureNullary = func|counter|()->s32
    {
        counter += 1     // swc-expected-error {{sema_err_assign_to_capture}}
        return counter
    }
}

// The alias form follows the same rule.
#test
{
    let start = 10
    let bad: ClosureNullary = func|value = start|()->s32
    {
        value = 0     // swc-expected-error {{sema_err_assign_to_capture}}
        return value
    }
}

struct Total
{
    value: s32
    items: [2] s32
}

// A field of the copy cannot change either.
#test
{
    var total: Total
    let bad:   ClosureNullary = func|total|()->s32
    {
        total.value += 1     // swc-expected-error {{sema_err_assign_to_capture}}
        return total.value
    }
}

// Nor an element of an array, whether the capture is the array or what holds it.
#test
{
    var values = [1, 2]
    var total: Total
    let bad:   ClosureNullary = func|values, total|()->s32
    {
        values[0]      = 3     // swc-expected-error {{sema_err_assign_to_capture}}
        total.items[1] = 3     // swc-expected-error {{sema_err_assign_to_capture}}
        return values[0] + total.items[1]
    }
}

// A dot without a name stands for the copy as well.
#test
{
    var total: Total
    let bad:   ClosureNullary = func|total|()->s32
    {
        with total
        {
            .value = 1     // swc-expected-error {{sema_err_assign_to_capture}}
        }

        return total.value
    }
}
