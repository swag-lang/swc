#global #[Swag.StrictSafety]
#global private
using Core

// The view that a private function moves can come from two fields of what its parameter leads to: its callers know both.

struct Item
{
    value: s32
    name:  String
}

struct Box
{
    #[Swag.View]
    left:  maybe *Item
    #[Swag.View]
    right: maybe *Item
}

struct Desk
{
    #[Swag.View]
    box:  maybe *Box
    #[Swag.View]
    last: maybe *Item
}

func takesOne(desk: *Desk, isLeft: bool)
{
    if let box = desk.box
    {
        desk.last = isLeft ? box.left : box.right
    }
}

func takesOther(desk: *Desk, isLeft: bool)
{
    if let box = desk.box
    {
        desk.last = isLeft ? box.right : box.left
    }
}

// One field of the box shows what the other one does before the view goes further.
func movesLeft(desk: *Desk, isMoved: bool)
{
    if let box = desk.box
    {
        if isMoved { box.left = box.right; }
        desk.last = box.left
    }
}

func movesRight(desk: *Desk, isMoved: bool)
{
    if let box = desk.box
    {
        if isMoved { box.right = box.left; }
        desk.last = box.right
    }
}

// Wrong: 'last' shows the item of 'right'.
func readsRight()->s32
{
    var first: Item
    var box  = Box{left: ref first}
    var desk = Desk{box: ref box}
    if true
    {
        var item: Item
        box.right = ref item
        takesOne(ref desk, false)
        box.right = null
    }

    let last = desk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

func readsLeft()->s32
{
    var first: Item
    var box  = Box{right: ref first}
    var desk = Desk{box: ref box}
    if true
    {
        var item: Item
        box.left = ref item
        takesOne(ref desk, true)
        box.left = null
    }

    let last = desk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

func readsRightOther()->s32
{
    var first: Item
    var box  = Box{left: ref first}
    var desk = Desk{box: ref box}
    if true
    {
        var item: Item
        box.right = ref item
        takesOther(ref desk, true)
        box.right = null
    }

    let last = desk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

func readsLeftOther()->s32
{
    var first: Item
    var box  = Box{right: ref first}
    var desk = Desk{box: ref box}
    if true
    {
        var item: Item
        box.left = ref item
        takesOther(ref desk, false)
        box.left = null
    }

    let last = desk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

func movesLeftrighttrue()->s32
{
    var first: Item
    var box  = Box{left: ref first}
    var desk = Desk{box: ref box}
    if true
    {
        var item: Item
        box.right = ref item
        movesLeft(ref desk, true)
        box = {}
    }

    let last = desk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

func movesLeftlefttrue()->s32
{
    var first: Item
    var box  = Box{right: ref first}
    var desk = Desk{box: ref box}
    if true
    {
        var item: Item
        box.left = ref item
        movesLeft(ref desk, true)
        box = {}
    }

    let last = desk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

func movesLeftleftfalse()->s32
{
    var first: Item
    var box  = Box{right: ref first}
    var desk = Desk{box: ref box}
    if true
    {
        var item: Item
        box.left = ref item
        movesLeft(ref desk, false)
        box = {}
    }

    let last = desk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

func movesRightrighttrue()->s32
{
    var first: Item
    var box  = Box{left: ref first}
    var desk = Desk{box: ref box}
    if true
    {
        var item: Item
        box.right = ref item
        movesRight(ref desk, true)
        box = {}
    }

    let last = desk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

func movesRightrightfalse()->s32
{
    var first: Item
    var box  = Box{left: ref first}
    var desk = Desk{box: ref box}
    if true
    {
        var item: Item
        box.right = ref item
        movesRight(ref desk, false)
        box = {}
    }

    let last = desk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

func movesRightlefttrue()->s32
{
    var first: Item
    var box  = Box{right: ref first}
    var desk = Desk{box: ref box}
    if true
    {
        var item: Item
        box.left = ref item
        movesRight(ref desk, true)
        box = {}
    }

    let last = desk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

// Right: each item lives as long as the desk.
func readsBoth()->s32
{
    var first, second: Item
    var box  = Box{ref first, ref second}
    var desk = Desk{box: ref box}
    takesOne(ref desk, true)
    let last = desk.last
    return last ? last.value : 0
}
