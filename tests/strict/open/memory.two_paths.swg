#global #[Swag.StrictSafety]
#global private
using Core

// Two views can show the same object, so what one of them ends is ended for the other.

struct Window
{
    items: Array!{u32}
    text:  String
}

struct Holder
{
    #[Swag.View]
    text: string
}

func sameElement(all: *Array!{Window}, first, second: u64)
    where ends any Window.items
{
    let a = ref all[first]
    let b = ref all[second]
    let v = ref b.items[0]
    a.items.clear()
    deref v += 1     // swc-expected-error {{strict_err_ended_view}}
}

func twoParameters(a, b: *Window)
    where ends a.text
{
    let text = b.text.toString()
    a.text.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func throughAHolder()
{
    var name   = String.from("a")
    var holder = Holder{""}
    let p      = ref holder
    p.text = name.toString()
    name.clear()
    discard holder.text.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: another field of any window.
func anotherField(a, b: *Window)
    where ends a.text
{
    let v = ref b.items[0]
    a.text.clear()
    deref v += 1
}

// Right: two locals.
func twoLocals()
{
    var a: Window
    var b: Window
    b.items.add(1)
    let v = ref b.items[0]
    a.items.clear()
    deref v += 1
}

// Right: both change a number of one object, and nothing ends.
func twoWriters(a, b: *Window)
{
    a.items[0] = 1
    b.items[0] = 2
}
