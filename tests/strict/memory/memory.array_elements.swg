#global #[Swag.StrictSafety]
#global private
using Core

// What a function shows of a slice can be any element of the array.

func pick(values: [..] const string)->string
    where result from values
{
    return values[values.count - 1]
}

func picksTheFirst()
{
    var first  = String.from("a")
    var second = String.from("b")
    let texts  = [first.toString(), second.toString()]
    let text   = pick(texts)
    first.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func picksTheSecond()
{
    var first  = String.from("a")
    var second = String.from("b")
    let texts  = [first.toString(), second.toString()]
    let text   = pick(texts)
    second.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func picksALiteral()
{
    var first  = String.from("a")
    var second = String.from("b")
    let text   = pick([first.toString(), second.toString()])
    second.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func readsAnElement(at: u64)
{
    var first  = String.from("a")
    var second = String.from("b")
    let texts  = [first.toString(), second.toString()]
    let text   = texts[at % 2]
    second.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func readsBefore()
{
    var first  = String.from("a")
    var second = String.from("b")
    let text   = pick([first.toString(), second.toString()])
    discard text.count
    second.clear()
}
