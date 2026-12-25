#global #[Swag.StrictSafety]
#global private
using Core

// What a call gives has a field of type `any`. The object that is taken out of it is the one that the field shows, as when the field is read
// from the variable.

struct Leaf
{
    items: Array!{u64}
}

struct Box
{
    #[Swag.View]
    content: any
}

struct Case
{
    #[Swag.View]
    box: *Box
}

func boxOf(top: *Box)->*Box
    where result from top => top

func boxIn(top: *Case)->*Box
    where result from top.box => top.box

func contentOf(top: *Box)->any
    where result from top.content => top.content

func takenThroughACall()
{
    var leaf = Leaf{}
    var box  = Box{ref leaf}
    let one  = assume cast(*Leaf, boxOf(ref box).content)
    let view = one.items.toSlice()
    leaf.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func takenThroughTwoCalls()
{
    var leaf = Leaf{}
    var box  = Box{ref leaf}
    let one  = assume cast(*Leaf, boxOf(boxOf(ref box)).content)
    let view = one.items.toSlice()
    leaf.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func takenBehindAnAddress()
{
    var leaf = Leaf{}
    var box  = Box{ref leaf}
    var top  = Case{ref box}
    let one  = assume cast(*Leaf, boxIn(ref top).content)
    let view = one.items.toSlice()
    leaf.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func givenByACall()
{
    var leaf = Leaf{}
    var box  = Box{ref leaf}
    let one  = assume cast(*Leaf, contentOf(ref box))
    let view = one.items.toSlice()
    leaf.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

// The object ends by what the cast found.
func endedThroughTheCast()
{
    var leaf = Leaf{}
    var box  = Box{ref leaf}
    let view = leaf.items.toSlice()
    let one  = assume cast(*Leaf, boxOf(ref box).content)
    one.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

// One of two objects.
func oneOfTwo(isFirst: bool)
{
    var leaf  = Leaf{}
    var other = Leaf{}
    var box   = Box{ref leaf}
    var last  = Box{ref other}
    let one   = assume cast(*Leaf, boxOf(isFirst ? ref box : ref last).content)
    let view  = one.items.toSlice()
    other.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func leaves()->[..] const u64
{
    var leaf = Leaf{}
    var box  = Box{ref leaf}
    let one  = assume cast(*Leaf, boxOf(ref box).content)
    return one.items.toSlice()     // swc-expected-error {{strict_err_escaping_view}}
}

// Right.
func takenAgain()
{
    var leaf = Leaf{}
    var box  = Box{ref leaf}
    let one  = assume cast(*Leaf, boxOf(ref box).content)
    leaf.items.clear()
    one.items.add(1)
    discard one.items.count
}

func ofAnotherObject()
{
    var leaf  = Leaf{}
    var other = Leaf{}
    var box   = Box{ref leaf}
    let one   = assume cast(*Leaf, boxOf(ref box).content)
    let view  = one.items.toSlice()
    other.items.clear()
    discard view.count
}

func usedBeforeTheEnd()->u64
{
    var leaf = Leaf{}
    var box  = Box{ref leaf}
    let one  = assume cast(*Leaf, boxOf(ref box).content)
    let view = one.items.toSlice()
    let size = view.count
    leaf.items.clear()
    return size
}
