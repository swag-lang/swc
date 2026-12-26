#global #[Swag.StrictSafety]
#global private
using Core

// A list of structs has the closures of its elements.

struct Binding
{
    tag: u64
    #[Swag.View]
    invoke: func||()
}

func inAListOfStructs()
{
    var name = String.from("a")
    let text = name.toString()
    var all: Array!{Binding}
    all.add({tag: 1, invoke: func|ref name|() { name.clear(); }})
    all[0].invoke()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func aSliceOfThem(call: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var all: Array!{Binding}
    all.add({tag: 1, invoke: func|ref name|() { name.clear(); }})
    let some = all.toSlice()
    if call { some[0].invoke(); }
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func onlyThere()
{
    var name = String.from("a")
    let text = name.toString()
    var all: Array!{Binding}
    all.add({tag: 1, invoke: func|ref name|() { name.clear(); }})
    discard text.count
}
