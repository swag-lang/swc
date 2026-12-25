#global #[Swag.StrictSafety]
#global private
using Core

// An object has a list of addresses, and a call gives this object, or a part of another one. One side names an element by an index that
// nothing tells, and the other side by a number: both can be the same element.

struct Leaf
{
    items: Array!{u64}
}

struct Few
{
    #[Swag.View]
    all: [4] maybe *Leaf
}

struct Top
{
    #[Swag.View]
    left:  *Few
    #[Swag.View]
    right: *Few
}

struct Outer
{
    before: Few
    few:    Few
}

func fewOf(top: *Top)->*Few
    where result from top => top.left

func fewIn(top: *Outer)->*Few
    where result from top => ref top.few

func storedAnywhere(at: u64)
{
    var leaf  = Leaf{}
    var few   = Few{}
    var top   = Top{ref few, ref few}
    few.all[at] = ref leaf
    let view = (unwrap fewOf(ref top).all[2]).items.toSlice()
    leaf.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func readAnywhere(at: u64)
{
    var leaf  = Leaf{}
    var few   = Few{}
    var top   = Top{ref few, ref few}
    few.all[2] = ref leaf
    let view = (unwrap fewOf(ref top).all[at]).items.toSlice()
    leaf.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func storedAnywhereInAPart(at: u64)
{
    var leaf  = Leaf{}
    var outer = Outer{}
    outer.few.all[at] = ref leaf
    let view = (unwrap fewIn(ref outer).all[2]).items.toSlice()
    leaf.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func readAnywhereInAPart(at: u64)
{
    var leaf  = Leaf{}
    var outer = Outer{}
    outer.few.all[2] = ref leaf
    let view = (unwrap fewIn(ref outer).all[at]).items.toSlice()
    leaf.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func storedAnywhereByACall(at: u64)
{
    var leaf  = Leaf{}
    var few   = Few{}
    var top   = Top{ref few, ref few}
    fewOf(ref top).all[at] = ref leaf
    let view = (unwrap few.all[2]).items.toSlice()
    leaf.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func storedByACall(at: u64)
{
    var leaf  = Leaf{}
    var few   = Few{}
    var top   = Top{ref few, ref few}
    fewOf(ref top).all[2] = ref leaf
    let view = (unwrap few.all[at]).items.toSlice()
    leaf.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}
