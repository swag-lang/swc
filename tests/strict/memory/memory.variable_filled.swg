#global #[Swag.StrictSafety]
#global public
using Core

// A variable that is filled as a whole keeps nothing of what it had, not even when the code indexes it: what ended before is no part of it.

struct Row
{
    #[Swag.View]
    rows: [2] [..] const u16 = [[], []]
}

func read(row: *const Row)->u64 => row.rows[0].count

// Right: the list grows before the variable exists.
func fill()
{
    var wide: Array!{u16}
    wide.resize(16)
    var source: Row
    for i in 2
    {
        source.rows[i] = wide.toSlice()
        discard read(ref source)
    }
}

// Right: each turn has a variable of its own, and starts with an empty one.
func fillEachTurn()
{
    var wide: Array!{u16}
    for turn in 3
    {
        wide.resize(16 * turn + 16)
        var source: Row
        for i in 2
        {
            source.rows[i] = wide.toSlice()
        }

        discard read(ref source)
    }
}

// Right: the variable is empty again.
func emptyAgain()
{
    var wide: Array!{u16}
    wide.resize(16)
    var source: Row
    for i in 2
    {
        source.rows[i] = wide.toSlice()
    }

    wide.resize(32)
    source = {}
    discard read(ref source)
}

// Wrong: the list grows after a view of it went in the variable.
func growBetween()
{
    var wide: Array!{u16}
    wide.resize(16)
    var source: Row
    for i in 2
    {
        source.rows[i] = wide.toSlice()
        wide.resize(32)
        discard read(ref source)     // swc-expected-error {{strict_err_ended_view}}
    }
}

// Wrong: one element is new, and the other one is not.
func fillOne()
{
    var wide: Array!{u16}
    wide.resize(16)
    var source: Row
    for i in 2
    {
        source.rows[i] = wide.toSlice()
    }

    wide.resize(32)
    source.rows[1] = wide.toSlice()
    discard read(ref source)     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the variable goes on through the turns.
func fillInTurn()
{
    var wide: Array!{u16}
    var source: Row
    for turn in 3
    {
        wide.resize(16 * turn + 16)
        source.rows[turn & 1] = wide.toSlice()
        discard read(ref source)     // swc-expected-error {{strict_err_ended_view}}
    }
}
