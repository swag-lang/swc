#global #[Swag.StrictSafety]
#global private
using Core

// A view that goes from one part of a parameter to another part of the same one is kept there: the caller can end what the first one showed, and
// clear only this one. The signature of a function that others call says it, and the body of a private function is read.

struct Item
{
    value: s32
    name:  String
}

struct Far
{
    #[Swag.View]
    item: maybe *Item
}

struct Ways
{
    #[Swag.View]
    far: maybe *Far
    #[Swag.View]
    near: maybe *Item
    #[Swag.View]
    spare: maybe *Item
}

// The function of the source is read: each caller knows that the field moves.
func passes(ways: *Ways)
{
    if let far = ways.far
    {
        far.item = ways.near
    }
}

func passesAside(ways: *Ways)
{
    ways.spare = ways.near
}

// Wrong: 'far' still shows the item that ends.
func readsFar()->s32
{
    var far: Far
    var ways = Ways{far: ref far}
    if true
    {
        var item: Item
        ways.near = ref item
        passes(ref ways)
        ways.near = null
    }

    let last = far.item     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

// Wrong: the other field shows it.
func readsSpare()->s32
{
    var far: Far
    var ways = Ways{far: ref far}
    if true
    {
        var item: Item
        ways.near = ref item
        passesAside(ref ways)
        ways.near = null
    }

    let last = ways.spare     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

// Right: the field that is read never showed the item.
func readsOther()->s32
{
    var far: Far
    var ways = Ways{far: ref far}
    if true
    {
        var item: Item
        ways.near = ref item
        passes(ref ways)
        ways.near = null
    }

    let last = ways.spare
    return last ? last.value : 0
}

// Right: the item lives as long as the read.
func readsInTime()->s32
{
    var far:  Far
    var item: Item
    var ways = Ways{far: ref far, near: ref item}
    passes(ref ways)
    let last = far.item
    return last ? last.value : 0
}

// Wrong: another source calls this one, and learns nothing.
internal func passesUnsaid(ways: *Ways)
{
    if let far = ways.far
    {
        far.item = ways.near     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Right: the clause names two parts of one parameter.
internal func passesSaid(ways: *Ways)
    where ways.far keeps ways.near
{
    if let far = ways.far
    {
        far.item = ways.near
    }
}

// Right.
internal func passesAsideSaid(ways: *Ways)
    where ways.spare keeps ways.near
{
    ways.spare = ways.near
}

// Wrong: the clause names another field.
internal func passesAsideWrongly(ways: *Ways)
    where ways.spare keeps ways.far
{
    ways.spare = ways.near     // swc-expected-error {{strict_err_missing_clause}}
}

// Wrong: the clause tells that the item is there.
func readsSaid()->s32
{
    var far: Far
    var ways = Ways{far: ref far}
    if true
    {
        var item: Item
        ways.near = ref item
        passesSaid(ref ways)
        ways.near = null
    }

    let last = far.item     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

// Wrong.
func readsSpareSaid()->s32
{
    var far: Far
    var ways = Ways{far: ref far}
    if true
    {
        var item: Item
        ways.near = ref item
        passesAsideSaid(ref ways)
        ways.near = null
    }

    let last = ways.spare     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

// Right: a field that shows the same thing again changes nothing for the callers.
internal func keepsItsOwn(ways: *Ways)
{
    let near = ways.near
    ways.near = near
}

// Strict code of the module calls these functions. Nobody would know what is behind these fields otherwise, and no clause would be missing.
func asks(ways: *Ways)
{
    passesUnsaid(ways)
    passesAsideWrongly(ways)
}
