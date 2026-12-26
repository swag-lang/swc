#global #[Swag.StrictSafety]
#global private
using Core

// The address of a variable stays good when a call ends only what a list owns, also in a variable that can have an address of the list at another
// time. It ends with the block of the variable, and an address of the list ends with what the list owns.

func lastOf(list: *Array!{u64})->u64
    where ends list.buffer
{
    let none = 1_u64
    var best = ref none
    list.add(5)
    if list.count != 0
    {
        best = ref list[0]
    }

    return deref best
}

// Accepted today: the first address is taken after `add`.
func lastAfter(list: *Array!{u64})->u64
    where ends list.buffer
{
    let none = 1_u64
    list.add(5)
    var best = ref none
    if list.count != 0
    {
        best = ref list[0]
    }

    return deref best
}

func addressBefore(list: *Array!{u64})->u64
    where ends list.buffer
{
    let none = 1_u64
    var best = ref none
    if list.count != 0
    {
        best = ref list[0]
    }

    list.add(5)
    return deref best     // swc-expected-error {{strict_err_ended_view}}
}

func inLoop(list: *Array!{u64})->u64
    where ends list.buffer
{
    let none = 1_u64
    var best = ref none
    var sum  = 0_u64
    for i in list.count
    {
        list.add(5)
        sum  += deref best     // swc-expected-error {{strict_err_ended_view}}
        best = ref list[i]
    }

    return sum
}

func copied(list: *Array!{u64})->u64
    where ends list.buffer
{
    let none = 1_u64
    var best = ref none
    if list.count != 0
    {
        best = ref list[0]
    }

    let other = best
    best = ref none
    list.add(5)
    return deref best + deref other     // swc-expected-error {{strict_err_ended_view}}
}

func ofInnerBlock(list: *Array!{u64})->u64
    where ends list.buffer
{
    let none = 1_u64
    var best = ref none
    if list.count == 0
    {
        let inner = 2_u64
        best = ref inner
    }
    else
    {
        best = ref list[0]
    }

    return deref best     // swc-expected-error {{strict_err_ended_view}}
}

struct Choice
{
    #[Swag.View]
    best: maybe *const u64
}

func inField(list: *Array!{u64})->u64
    where ends list.buffer
{
    let none   = 1_u64
    var choice = Choice{ref none}
    list.add(5)
    if list.count != 0
    {
        choice.best = ref list[0]
    }

    let best = choice.best
    return best ? deref best : 0
}

func inFieldBefore(list: *Array!{u64})->u64
    where ends list.buffer
{
    let none   = 1_u64
    var choice = Choice{ref none}
    if list.count != 0
    {
        choice.best = ref list[0]
    }

    list.add(5)
    let best = choice.best     // swc-expected-error {{strict_err_ended_view}}
    return best ? deref best : 0
}

// The variable has a list of its own: its address stays good, and not the address of an element.
func ofOwnList(list: *Array!{u64})->u64
    where ends list.buffer
{
    var mine: Array!{u64}
    mine.add(1)
    var best = ref mine
    if list.count == 3
    {
        best = list
    }

    mine.add(2)
    return best.count
}

func elementOfOwnList(list: *Array!{u64})->u64
{
    var mine: Array!{u64}
    mine.add(1)
    var best = ref mine[0]
    if list.count == 3
    {
        best = ref list[0]
    }

    mine.add(2)
    return deref best     // swc-expected-error {{strict_err_ended_view}}
}
