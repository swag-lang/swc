#global #[Swag.StrictSafety]
#global internal

using Core

// A cast finds the whole struct from an address of a part that it lends. What is in the whole struct is not in the part, so a clause
// names it by its type.

struct WholePoint { x, y: s32 }

#[Swag.DynCast]
struct WholePart
{
    x: s32
}

struct WholeFirst
{
    using part: WholePart
    names:      Array!{WholePoint}
    #[Swag.View]
    seen:       [..] const u8
}

// The part does not need to be at the start.
struct WholeLater
{
    names:      Array!{WholePoint}
    using part: WholePart
}

func clearsFirst(part: *WholePart)
    where ends any WholeFirst.names
{
    let whole = assume cast(*WholeFirst, part)
    whole.names.clear()
}

func clearsLater(part: *WholePart)
    where ends any WholeLater.names
{
    let whole = expect cast(*WholeLater, part)
    whole.names.clear()
}

func clearsSilently(part: *WholePart)
{
    let whole = assume cast(*WholeFirst, part)
    whole.names.clear()     // swc-expected-error {{strict_err_missing_clause}}
}

// The part does not own what ends.
func clearsWrongly(part: *WholePart)
    where ends part
{
    let whole = catch cast(*WholeLater, part) { return; }
    whole.names.clear()     // swc-expected-error {{strict_err_missing_clause}}
}

func keepsSilently(part: *WholePart, text: [..] const u8)
{
    let whole = assume cast(*WholeFirst, part)
    whole.seen = text     // swc-expected-error {{strict_err_missing_clause}}
}

func changesPart(part: *WholePart)
{
    let whole = assume cast(*WholeFirst, part)
    whole.x = 4
}

func namesOf(part: *WholePart)->[..] WholePoint
    where result from part
{
    let whole = assume cast(*WholeLater, part)
    return whole.names.toSlice()
}

func readsAfterChange(whole: *WholeFirst)->s32
{
    let names = whole.names.toSlice()
    changesPart(ref whole.part)
    return names[0].x
}

func readsAfterFirst(whole: *WholeFirst)->s32
    where ends any WholeFirst.names
{
    let names = whole.names.toSlice()
    clearsFirst(ref whole.part)
    return names[0].x     // swc-expected-error {{strict_err_ended_view}}
}

func readsAfterLater(whole: *WholeLater)->s32
    where ends any WholeLater.names
{
    let names = whole.names.toSlice()
    clearsLater(ref whole.part)
    return names[0].x     // swc-expected-error {{strict_err_ended_view}}
}

func readsNamesOf(whole: *WholeLater)->s32
    where ends whole.names
{
    let names = namesOf(ref whole.part)
    whole.names.clear()
    return names[0].x     // swc-expected-error {{strict_err_ended_view}}
}

// The variable is the whole struct that the cast finds.
func readsOwn()->s32
{
    var whole = WholeFirst{seen: []}
    whole.names.add({1, 2})
    let names = whole.names.toSlice()
    let other = assume cast(*WholeFirst, ref whole.part)
    other.names.clear()
    return names[0].x     // swc-expected-error {{strict_err_ended_view}}
}

func readsOwnCount()->u64
{
    var whole = WholeFirst{seen: []}
    whole.names.add({1, 2})
    let other = assume cast(*WholeFirst, ref whole.part)
    other.names.clear()
    return whole.names.count
}
