#global #[Swag.StrictSafety]
#global private
using Core

// A closure that is behind two addresses, or in a list, runs by each address that can lead to it, and gives what it captured.

struct Holder
{
    #[Swag.View]
    first: *Slot
    #[Swag.View]
    second: *Slot
}

struct Slot
{
    #[Swag.View]
    onClick: maybe func||()
    all:     Array!{func||()}
    #[Swag.View]
    give: maybe func||()->string
}

func slotOf(h: *Holder, first: bool)->*Slot
    where result from h
{
    return first ? h.first : h.second
}

func fireAll(s: *Slot)
{
    for i in s.all.count
    {
        s.all[i]()
    }
    s.onClick!()
}

func fireHolder(h: *Holder)
{
    fireAll(h.first)
}

func deeper(first: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var s, t: Slot
    var h    = Holder{ref s, ref t}
    slotOf(ref h, first).onClick = func|ref name|() { name.clear(); }
    h.first.onClick!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func deeperGiven(first: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var s, t: Slot
    var h    = Holder{ref s, ref t}
    slotOf(ref h, first).onClick = func|ref name|() { name.clear(); }
    fireHolder(ref h)      // swc-expected-error {{strict_err_shared_argument}}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func byTheVariable(first: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var s, t: Slot
    var h    = Holder{ref s, ref t}
    slotOf(ref h, first).onClick = func|ref name|() { name.clear(); }
    t.onClick!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func anElement()
{
    var name = String.from("a")
    let text = name.toString()
    var s: Slot
    s.all.add(func|ref name|() { name.clear(); })
    let one  = ref s.all[0]
    let call = deref one
    call()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func aCopy()
{
    var name = String.from("a")
    let text = name.toString()
    var s: Slot
    s.all.add(func|ref name|() { name.clear(); })
    let one = s.all[0]
    one()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func aTurn()
{
    var name = String.from("a")
    let text = name.toString()
    var s: Slot
    s.all.add(func|ref name|() { name.clear(); })
    for one in s.all
    {
        one()
    }
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func gives()
{
    var name = String.from("a")
    var all: Array!{func||()->string}
    all.add(func|ref name|()->string { return name.toString(); })
    let text = all[0]()
    name.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
// Right: nothing puts the closure in the object that is called.
func notCalled()
{
    var name = String.from("a")
    let text = name.toString()
    var s, t: Slot
    s.all.add(func|ref name|() { name.clear(); })
    fireAll(ref t)
    discard text.count
}
