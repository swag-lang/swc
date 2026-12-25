#global #[Swag.StrictSafety]
#global private
using Core

// A wrong program that is accepted: what a call gives has a field of type `any`, and the object that is taken out of it is not known as
// the one that the field shows. The same field read from the variable gives the error.

struct Leaf
{
    items: Array!{u64}
}

struct Box
{
    #[Swag.View]
    content: any
}

func boxOf(top: *Box)->*Box
    where result from top => top

func takenThroughACall()
{
    var leaf = Leaf{}
    var box  = Box{ref leaf}
    let one  = assume cast(*Leaf, boxOf(ref box).content)
    let view = one.items.toSlice()
    leaf.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}
