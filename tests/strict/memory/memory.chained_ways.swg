#global #[Swag.StrictSafety]
#global private
using Core

// Calls follow each other from object to object, and each object leads to the next one by two fields. What the last call gives is then inside
// what another call gave, and the fields of the first object lead there too.

struct Leaf
{
    items: Array!{u64}
}

struct Two
{
    #[Swag.View]
    left:  *Leaf
    #[Swag.View]
    right: *Leaf
}

struct Four
{
    #[Swag.View]
    left:  *Two
    #[Swag.View]
    right: *Two
}

struct Eight
{
    #[Swag.View]
    left:  *Four
    #[Swag.View]
    right: *Four
}

func leafOf(top: *Two)->*Leaf
    where result from top => top.left

func twoOf(top: *Four)->*Two
    where result from top => top.left

func fourOf(top: *Eight)->*Four
    where result from top => top.left

func endedAtTheEnd()
{
    var first  = Leaf{}
    var second = Leaf{}
    var left   = Two{ref first, ref second}
    var right  = Two{ref second, ref first}
    var ahead  = Four{ref left, ref right}
    var behind = Four{ref right, ref left}
    var eight  = Eight{ref ahead, ref behind}
    let view   = leafOf(twoOf(fourOf(ref eight))).items.toSlice()
    first.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func namedOnTheWay()
{
    var leaf  = Leaf{}
    var two   = Two{ref leaf, ref leaf}
    var four  = Four{ref two, ref two}
    var eight = Eight{ref four, ref four}
    let ahead = fourOf(ref eight)
    let view  = twoOf(ahead).right.items.toSlice()
    leaf.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func endedByACall()
{
    var leaf  = Leaf{}
    var two   = Two{ref leaf, ref leaf}
    var four  = Four{ref two, ref two}
    var eight = Eight{ref four, ref four}
    let view = leaf.items.toSlice()
    twoOf(fourOf(ref eight)).right.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

// What is written by the field of a result goes to the first object, though nothing reads the ones between them.
func writtenByTwoCalls()
{
    var leaf  = Leaf{}
    var other = Leaf{}
    var two   = Two{ref leaf, ref leaf}
    var four  = Four{ref two, ref two}
    var eight = Eight{ref four, ref four}
    twoOf(fourOf(ref eight)).left = ref other
    let view = two.left.items.toSlice()
    other.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func writtenThenPassed()
{
    var leaf  = Leaf{}
    var other = Leaf{}
    var two   = Two{ref leaf, ref leaf}
    var four  = Four{ref two, ref two}
    var eight = Eight{ref four, ref four}
    twoOf(fourOf(ref eight)).left = ref other
    let view = leafOf(ref two).items.toSlice()
    other.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func writtenThenFollowed()
{
    var leaf  = Leaf{}
    var other = Leaf{}
    var two   = Two{ref leaf, ref leaf}
    var four  = Four{ref two, ref two}
    var eight = Eight{ref four, ref four}
    twoOf(fourOf(ref eight)).left = ref other
    let view = eight.left.left.left.items.toSlice()
    other.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

func writtenThenCalled()
{
    var leaf  = Leaf{}
    var other = Leaf{}
    var two   = Two{ref leaf, ref leaf}
    var four  = Four{ref two, ref two}
    var eight = Eight{ref four, ref four}
    let ahead = fourOf(ref eight)
    twoOf(ahead).left = ref other
    let view = leafOf(twoOf(ahead)).items.toSlice()
    other.items.clear()
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: nothing leads to the other object.
func leadsElsewhere()
{
    var leaf  = Leaf{}
    var other = Leaf{}
    var two   = Two{ref leaf, ref leaf}
    var four  = Four{ref two, ref two}
    var eight = Eight{ref four, ref four}
    let view = leafOf(twoOf(fourOf(ref eight))).items.toSlice()
    other.items.clear()
    discard view.count
}

// Right: what is written goes to the objects of the chain only.
func writtenElsewhere()
{
    var leaf  = Leaf{}
    var other = Leaf{}
    var two   = Two{ref leaf, ref leaf}
    var four  = Four{ref two, ref two}
    var eight = Eight{ref four, ref four}
    var third = Leaf{}
    var apart = Two{ref third, ref third}
    twoOf(fourOf(ref eight)).left = ref other
    let view = apart.left.items.toSlice()
    other.items.clear()
    discard view.count
}
