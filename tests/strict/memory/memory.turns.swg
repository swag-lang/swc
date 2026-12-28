#global #[Swag.StrictSafety]
#global private
using Core

// A variable that shows several things in turn: the end of one says nothing about the next one, unless the two can be read at the
// same place.

func afterAnother()
{
    var first  = String.from("a")
    let second = String.from("b")
    var text   = first.toString()
    discard text.count
    text = second.toString()
    first.clear()
    discard text.count
}

func theFirstOne()->u64
{
    var first  = String.from("a")
    let second = String.from("b")
    var text   = first.toString()
    first.clear()
    let count = text.count     // swc-expected-error {{strict_err_ended_view}}
    text = second.toString()
    return count + text.count
}

func theSecondOne()->u64
{
    let first  = String.from("a")
    var second = String.from("b")
    var text   = first.toString()
    let count  = text.count
    text = second.toString()
    second.clear()
    return count + text.count     // swc-expected-error {{strict_err_ended_view}}
}

func whereTheyMeet(isSecond: bool)->u64
{
    var first  = String.from("a")
    let second = String.from("b")
    var text   = first.toString()
    if isSecond
    {
        text = second.toString()
    }

    first.clear()
    return text.count     // swc-expected-error {{strict_err_ended_view}}
}

func readInAStatement(isSecond: bool)
{
    var first  = String.from("a")
    let second = String.from("b")
    var text   = first.toString()
    if isSecond
    {
        text = second.toString()
    }

    first.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// The turn of the loop brings the view back.
func aroundALoop()->u64
{
    var first  = String.from("a")
    let second = String.from("b")
    var text   = second.toString()
    var total  = 0_u64
    for _ in 3
    {
        total += text.count     // swc-expected-error {{strict_err_ended_view}}
        text = first.toString()
        first.append("b")
    }

    return total
}

// Right: each turn takes its own view.
func inALoop()->u64
{
    var first = String.from("a")
    var total = 0_u64
    var text  = ""
    for _ in 3
    {
        first.append("b")
        text   = first.toString()
        total += text.count
    }

    return total
}

// Right: a cursor on one text, while another one changes.
func cursor(from: string)->u64
{
    var kept  = String.from("a")
    var rest  = from
    var total = 0_u64
    while rest.count > 1
    {
        rest = rest[1 to]
        kept.clear()
        total += rest.count
    }

    return total
}

func parameter(text: string)->u64
{
    var name  = String.from("a")
    var shown = text
    name.clear()
    var total = shown.count
    shown = name.toString()
    total += shown.count
    name.clear()
    return total + shown.count     // swc-expected-error {{strict_err_ended_view}}
}

func pointers(isSecond: bool)
{
    var first  = Array!{u32}{}
    var second = Array!{u32}{}
    first.add(1)
    second.add(2)
    var item = ref first[0]
    deref item = 3
    item = ref second[0]
    first.add(4)
    deref item = 5
    second.add(isSecond ? 1 : 2)
    deref item = 6     // swc-expected-error {{strict_err_ended_view}}
}
