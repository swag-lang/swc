#global #[Swag.StrictSafety]
#global private
using Core

// An 'any' shows the value that it was made from, and what this value shows.

struct Holder
{
    #[Swag.View]
    text: string
}

func ofAText()
{
    var name       = String.from("a")
    let value: any = name.toString()
    name.clear()
    discard (assume cast(string, value)).count     // swc-expected-error {{strict_err_ended_view}}
}

func ofAStructure()
{
    var name       = String.from("a")
    let holder     = Holder{name.toString()}
    let value: any = holder
    name.clear()
    discard (assume cast(Holder, value)).text.count     // swc-expected-error {{strict_err_ended_view}}
}

func ofAVariable()
{
    var value: any = 1
    scope
    {
        var number = 3
        value  = number
        number += 1
    }

    discard assume cast(s32, value)     // swc-expected-error {{strict_err_ended_view}}
}

// Right: a constant never ends.
func ofAConstant()
{
    var value: any = 1
    scope
    {
        let number = 3
        value = number
    }

    discard assume cast(s32, value)
}

func endedThroughIt()
{
    var name       = String.from("a")
    let text       = name.toString()
    let value: any = ref name
    (assume cast(*String, value)).clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func leaves()->any
    where result from nothing
{
    var number = 1
    return cast(any, number)     // swc-expected-error {{strict_err_escaping_view}}
}

func firstOf(values: ...)->string => assume cast(string, values[0])

func variadic()
{
    var name = String.from("a")
    let text = firstOf(name.toString())
    name.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func firstText(values: string...)->string => values[0]

func variadicText()
{
    var name = String.from("a")
    let text = firstText(name.toString(), "b")
    name.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// A new argument pack does not renew the view saved from a previous turn.
func countArguments(values: ...)->u64 => values.count

func readsEndedText(owner: *String, turns: u64)
    where ends owner.buffer
{
    var view = ""
    for _ in turns
    {
        discard countArguments(view, 1, 2, 3, 4)     // swc-expected-error {{strict_err_ended_view}}
        view = owner.toString()
        owner.clear()
    }
}

// Right: it is read before.
func readBefore()
{
    var name       = String.from("a")
    let value: any = name.toString()
    discard (assume cast(string, value)).count
    name.clear()
}

// Right: it shows something else.
func ofAnother()
{
    var name       = String.from("a")
    let other      = 3
    let value: any = other
    name.clear()
    discard assume cast(s32, value)
}
