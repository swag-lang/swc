#global #[Swag.StrictSafety]
#global internal

using Core

// The result shows nothing yet on the way of a failure: the call that failed ended nothing of it.
struct Bad {}
struct Pair { first, second: Array!{u8} }

struct Shown
{
    view: [..] const u8 = []
    size: u64
}

func fill(a, b: *Array!{u8}) fail
    where ends a
    where ends b
{
    a.add(1_u8)
    if a.count > 5
    {
        fail Bad{}
    }

    b.clear()
}

func keep(s: *Shown, view: [..] const u8)
    where s.view keeps view
{
    s.view = view
}

// Right.
func given(s: *Pair)->[..] const u8 fail
    where ends s
{
    try fill(ref s.first, ref s.second)
    return s.second.toSlice()
}

func givenAfterTest(s: *Array!{u8})->[..] const u8 fail
    where ends s
{
    s.add(1)
    if s.count > 3
    {
        fail Bad{}
    }

    return s.toSlice()
}

func givenInLoop(s: *Pair)->[..] const u8 fail
    where ends s
{
    for i in 4_u32
    {
        if s.first.count > i
        {
            return s.first.toSlice()
        }

        try fill(ref s.first, ref s.second)
    }

    return []
}

func givenInStruct(s: *Pair)->Shown fail
    where ends s
{
    var result: #returntype
    try fill(ref s.first, ref s.second)
    result.view = s.second.toSlice()
    return result
}

// Wrong: the result has the view before.
func givenBefore(s: *Pair)->[..] const u8 fail
    where ends s
{
    let view = s.second.toSlice()
    try fill(ref s.first, ref s.second)
    return view     // swc-expected-error {{strict_err_ended_view}}
}

func givenInStructBefore(s: *Pair)->Shown fail
    where ends s
{
    var result: #returntype
    result.view = s.second.toSlice()
    try fill(ref s.first, ref s.second)
    return result     // swc-expected-error {{strict_err_ended_view}}
}

func givenByCallBefore(s: *Pair)->Shown fail
    where ends s
{
    var result: #returntype
    keep(ref result, s.second.toSlice())
    try fill(ref s.first, ref s.second)
    return result     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the last thing of each turn gives another view.
func givenAgainInLoop(s: *Pair)->Shown fail
    where ends s
{
    var result: #returntype
    for _ in 2
    {
        try fill(ref s.first, ref s.second)
        result.view = s.second.toSlice()
    }

    return result
}

// Right: a part of what a call that can fail gives, twice.
func partOf(list: *Array!{u8}, other: *Array!{u8})->[..] u8 fail
    where result from list
    where ends list
    where ends other
{
    try fill(list, other)
    let place = list.toSlice()
    return place[1 to]
}

func partOfPart(list: *Array!{u8}, other: *Array!{u8})->[..] u8 fail
    where result from list
    where ends list
    where ends other
{
    let place = try partOf(list, other)
    return place[1 to]
}
