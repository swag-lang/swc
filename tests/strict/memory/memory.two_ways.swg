#global #[Swag.StrictSafety]
#global private
using Core

// Two fields of an object lead to the same type. What a call finds behind one of them can be read, and ended, by a field of its result.

struct Thing
{
    list: Array!{u64}
}

struct Inner
{
    #[Swag.View]
    thing: *Thing
}

struct Outer
{
    #[Swag.View]
    left:  *Inner
    #[Swag.View]
    right: *Inner
}

func innerOf(outer: *Outer)->*Inner
    where result from outer => outer.left

func thingOf(outer: *Outer)->*Thing
    where result from outer => outer.left.thing

func endedByAField()
{
    var thing = Thing{}
    var inner = Inner{ref thing}
    var outer = Outer{ref inner, ref inner}
    let one   = ref thing.list[0]
    innerOf(ref outer).thing.list.clear()
    discard deref one     // swc-expected-error {{strict_err_ended_view}}
}

func shownByAField()
{
    var thing = Thing{}
    var inner = Inner{ref thing}
    var outer = Outer{ref inner, ref inner}
    let one   = ref innerOf(ref outer).thing.list[0]
    thing.list.clear()
    discard deref one     // swc-expected-error {{strict_err_ended_view}}
}

func shownAndEndedByCalls()
{
    var thing = Thing{}
    var inner = Inner{ref thing}
    var outer = Outer{ref inner, ref inner}
    let one   = ref thingOf(ref outer).list[0]
    innerOf(ref outer).thing.list.clear()
    discard deref one     // swc-expected-error {{strict_err_ended_view}}
}

func twoObjects()
{
    var thing = Thing{}
    var left  = Inner{ref thing}
    var right = Inner{ref thing}
    var outer = Outer{ref left, ref right}
    let one   = ref innerOf(ref outer).thing.list[0]
    thingOf(ref outer).list.clear()
    discard deref one     // swc-expected-error {{strict_err_ended_view}}
}

// Right: nothing leads to the other local.
func anotherLocal()
{
    var thing = Thing{}
    var other = Thing{}
    var inner = Inner{ref thing}
    var outer = Outer{ref inner, ref inner}
    let one   = ref innerOf(ref outer).thing.list[0]
    other.list.clear()
    discard deref one
}

// What is written by a field of the result is what the local shows.
func writtenByAField()
{
    var thing = Thing{}
    var other = Thing{}
    var inner = Inner{ref thing}
    var outer = Outer{ref inner, ref inner}
    innerOf(ref outer).thing = ref other
    let one = ref inner.thing.list[0]
    other.list.clear()
    discard deref one     // swc-expected-error {{strict_err_ended_view}}
}
