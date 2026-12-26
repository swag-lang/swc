#global #[Swag.StrictSafety]
#global private
using Core

// The elements of an array share what they show, wherever the closure is in them.

struct Bell
{
    tag: u64
    #[Swag.View]
    onRing: maybe func||()
}

struct Two
{
    a: Bell
    b: Bell
}

func ring(bell: *Bell)
{
    bell.onRing!()
}

func inAnArray()
{
    var name = String.from("a")
    let text = name.toString()
    var bells: [4] Bell
    bells[2].onRing = func|ref name|() { name.clear(); }
    bells[2].onRing!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func inAnArrayByACall()
{
    var name = String.from("a")
    let text = name.toString()
    var bells: [4] Bell
    bells[2].onRing = func|ref name|() { name.clear(); }
    ring(ref bells[2])
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func inAnArrayOfAField(at: u64)
{
    var name = String.from("a")
    let text = name.toString()
    var all: [2] Two
    all[1].b.onRing = func|ref name|() { name.clear(); }
    if at < 2
    {
        ring(ref all[at].b)
    }

    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func anElement()
{
    var name = String.from("a")
    let text = name.toString()
    var all: Array!{Two}
    var one: Two
    one.b.onRing = func|ref name|() { name.clear(); }
    all.add(one)
    ring(ref all[0].b)     // swc-expected-error {{strict_err_shared_argument}}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// The bell takes its handler only after it rang.
func madeAfter()
{
    var name = String.from("a")
    let text = name.toString()
    var bell: Bell
    bell.onRing = func||() {}
    ring(ref bell)
    bell.onRing = func|ref name|() { name.clear(); }
    discard text.count
}
