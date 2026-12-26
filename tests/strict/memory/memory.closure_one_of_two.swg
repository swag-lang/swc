#global #[Swag.StrictSafety]
#global private
using Core

// Two fields of a value each have a closure, and a closure can be one of two.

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

func put(goal: *Bell, value: Bell)
    where goal keeps value
{
    deref goal = value
}

// Right: only the other field ends the name.
func theOtherField()
{
    var name = String.from("a")
    let text = name.toString()
    var two: Two
    put(ref two.a, {tag: 1, onRing: func||() {}})
    put(ref two.b, {tag: 1, onRing: func|ref name|() { name.clear(); }})
    ring(ref two.a)
    discard text.count
}

func partOf(two: *Two)->*Bell
    where result from two.a => ref two.a

// Right: the part that has the closure is not the one that rings.
func throughAPart()
{
    var name  = String.from("a")
    let text  = name.toString()
    var two: Two
    let first = partOf(ref two)
    first.onRing = func|ref name|() { name.clear(); }
    two.b.onRing = func||() {}
    ring(ref two.b)
    discard text.count
}

func making(name: *String)->func||()
    where result from name => func|name|() { name.clear(); }     // swc-expected-error {{strict_err_stored_capture}}

func runs(action: func||())
{
    action()
}

// Nobody tells what the closure of a function does, also when it can be another one.
func oneOfTwo(isFirst: bool)
{
    var name   = String.from("a")
    let text   = name.toString()
    let action = isFirst ? making(ref name) : func||() {}
    runs(action)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func replacedByAKnownOne(isFirst: bool)
{
    var name   = String.from("a")
    let text   = name.toString()
    var action = making(ref name)
    if isFirst
    {
        action = func||() {}
    }

    runs(action)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
