#global #[Swag.StrictSafety]
#global private
using Core

// A closure runs where the code calls it, whatever address leads to it: one of two variables, a part that a function gave, or a loop that
// comes back to the call.

struct Button
{
    #[Swag.View]
    onClick: maybe func||()
}

struct Pair
{
    a: Button
    b: Button
}

func pick(p: *Pair, first: bool)->*Button
    where result from p
{
    return first ? ref p.a : ref p.b
}

func fire(b: *Button)
{
    b.onClick!()
}

func storedInOneOfTwo(first: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var a, b: Button
    let p    = first ? ref a : ref b
    p.onClick = func|ref name|() { name.clear() }
    a.onClick!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func readFromOneOfTwo(first: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var a, b: Button
    a.onClick = func|ref name|() { name.clear() }
    let p = first ? ref a : ref b
    p.onClick!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func byAResult(first: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var pair: Pair
    pick(ref pair, first).onClick = func|ref name|() { name.clear() }
    pair.a.onClick!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func byAResultRead(first: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var pair: Pair
    pair.a.onClick = func|ref name|() { name.clear() }
    pick(ref pair, first).onClick!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func byAResultGiven(first: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var pair: Pair
    pair.a.onClick = func|ref name|() { name.clear() }
    fire(pick(ref pair, first))
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func byAResultStored(first: bool)
{
    var name = String.from("a")
    let text = name.toString()
    var pair: Pair
    pick(ref pair, first).onClick = func|ref name|() { name.clear() }
    fire(ref pair.a)       // swc-expected-error {{strict_err_shared_argument}}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func laterInALoop()
{
    var name = String.from("a")
    let text = name.toString()
    var a: Button
    for _ in 3
    {
        discard text.count     // swc-expected-error {{strict_err_ended_view}}
        a.onClick!()
        a.onClick = func|ref name|() { name.clear() }
    }
}

func laterGiven()
{
    var name = String.from("a")
    let text = name.toString()
    var a: Button
    for _ in 3
    {
        discard text.count     // swc-expected-error {{strict_err_ended_view}}
        fire(ref a)
        a.onClick = func|ref name|() { name.clear() }
    }
}
