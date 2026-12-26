#global #[Swag.StrictSafety]
#global private
using Core

// A call gives a part of an object. What goes through this part is in the object, at this place only.

struct Leaf
{
    items: Array!{u64}
}

struct Two
{
    #[Swag.View]
    left: *Leaf
    #[Swag.View]
    right: *Leaf
}

struct Outer
{
    before: Two
    two:    Two
    after:  Two
}

func middleOf(top: *Outer)->*Two
    where result from top.two => ref top.two

func writtenInThePart()
{
    var leaf  = Leaf{}
    var other = Leaf{}
    var third = Leaf{}
    var outer = Outer{{ref third, ref third}, {ref leaf, ref leaf}, {ref third, ref third}}
    middleOf(ref outer).left = ref other
    let view = outer.two.left.items.toSlice()
    other.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func readBeforeThePart()
{
    var leaf  = Leaf{}
    var other = Leaf{}
    var third = Leaf{}
    var outer = Outer{{ref third, ref third}, {ref leaf, ref leaf}, {ref third, ref third}}
    middleOf(ref outer).left = ref other
    let view = outer.before.left.items.toSlice()
    other.items.clear()
    discard view.count
}

func endedBesideThePart()
{
    var leaf  = Leaf{}
    var third = Leaf{}
    var outer = Outer{{ref third, ref third}, {ref leaf, ref leaf}, {ref third, ref third}}
    let view  = middleOf(ref outer).left.items.toSlice()
    third.items.clear()
    discard view.count
}

func endedAfterThePart()
{
    var leaf  = Leaf{}
    var third = Leaf{}
    var outer = Outer{{ref third, ref third}, {ref leaf, ref leaf}, {ref third, ref third}}
    let view  = middleOf(ref outer).left.items.toSlice()
    outer.after.left.items.clear()
    discard view.count
}
