#global #[Swag.StrictSafety]
#global public
using Core

// A write of a whole variable reaches each element of it, also those that no number tells apart. A write of one element whose number is not
// known repairs nothing, and makes nothing wrong before it happens.

struct Row
{
    #[Swag.View]
    rows: [2] [..] const u16 = [[], []]
}

func use(row: *const Row)->u64 => row.rows[0].count

// Right: nothing showed the values when the list grew.
func beforeStore(index: u64)->u64
{
    var wide: Array!{u16}
    wide.resize(16)
    var source: Row
    if index < 2
    {
        source.rows[index] = wide.toSlice()
    }

    return use(ref source)
}

// Right: the same in a loop, with the list that grew before it.
func inLoop()
{
    var wide: Array!{u16}
    var source: Row
    wide.resize(16)
    for i in 2
    {
        source.rows[i] = wide.toSlice()
        discard use(ref source)
    }
}

// Right: the whole variable receives a new value after the end.
func reset(index: u64)->u64
{
    var wide: Array!{u16}
    wide.resize(16)
    var source: Row
    if index < 2
    {
        source.rows[index] = wide.toSlice()
    }

    wide.resize(32)
    source = Row{}
    return use(ref source)
}

// Wrong: the list grew after the view was stored.
func endedAfter(index: u64)->u64
{
    var wide: Array!{u16}
    wide.resize(16)
    var source: Row
    if index < 2
    {
        source.rows[index] = wide.toSlice()
    }

    wide.resize(32)
    return use(ref source)     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the next turn reads what the turn before stored, after the list grew.
func endedInLoop()
{
    var wide: Array!{u16}
    wide.resize(16)
    var source: Row
    for i in 2
    {
        source.rows[i] = wide.toSlice()
        wide.resize(32)
        discard use(ref source)     // swc-expected-error {{strict_err_ended_view}}
    }
}

// Wrong: a constant in one element leaves the other one as it was.
func oneElement(index: u64)->u64
{
    var wide: Array!{u16}
    wide.resize(16)
    var source: Row
    source.rows[0] = wide.toSlice()
    wide.resize(32)
    if index < 2
    {
        source.rows[index] = []
    }

    return use(ref source)     // swc-expected-error {{strict_err_ended_view}}
}
