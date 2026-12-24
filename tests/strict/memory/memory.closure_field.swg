#global #[Swag.StrictSafety]
#global private
using Core

// A closure that ends a field of what it captured ends the views of this field, also the ones of the elements of a list.

struct Box
{
    name:    String
    numbers: Array!{u32}
}

func clearsNumbers(box: *Box)
{
    box.numbers.clear()
}

func element()
{
    var box   = Box{name: String.from("a")}
    let clear = func|ref box|() { box.numbers.clear(); }
    let one   = ref box.numbers[0]
    clear()
    discard deref one     // swc-expected-error {{strict_err_ended_view}}
}

func slice()
{
    var box = Box{name: String.from("a")}
    let add = func|ref box|() { box.numbers.add(1); }
    let all = box.numbers.toSlice()
    add()
    discard all[0]     // swc-expected-error {{strict_err_ended_view}}
}

func throughAFunction()
{
    var box   = Box{name: String.from("a")}
    let clear = func|ref box|() { clearsNumbers(ref box); }
    let one   = ref box.numbers[0]
    clear()
    discard deref one     // swc-expected-error {{strict_err_ended_view}}
}

func byTheFunction()
{
    var box = Box{name: String.from("a")}
    let one = ref box.numbers[0]
    clearsNumbers(ref box)
    discard deref one     // swc-expected-error {{strict_err_ended_view}}
}

func text()
{
    var box   = Box{name: String.from("a")}
    let clear = func|ref box|() { box.name.clear(); }
    let text  = box.name.toString()
    clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the closure ends the other field.
func otherField()
{
    var box   = Box{name: String.from("a")}
    let clear = func|ref box|() { box.name.clear(); }
    let all   = box.numbers.toSlice()
    clear()
    discard all.count
}
