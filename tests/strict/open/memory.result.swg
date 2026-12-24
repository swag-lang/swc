#global #[Swag.StrictSafety]
#global private
using Core

// What the result of a function shows, as its signature or the defaults say.

struct Holder
{
    text:  String
    other: String
}

impl Holder
{
    // Right: the result of a method shows its receiver.
    mtd const first()->string => .text.toString()

    mtd const wrong(given: string)->string
    {
        return given     // swc-expected-error {{strict_err_wrong_result}}
    }

    // Right: the clause says it.
    mtd const given(value: string)->string
        where result from value => value

    // Right.
    mtd const either(value: string)->string
        where result from .other or value => .other.isEmpty() ? value : .other.toString()

    mtd const eitherWrong(value: string)->string
        where result from .other
    {
        return .other.isEmpty() ? value : .other.toString()     // swc-expected-error {{strict_err_wrong_result}}
    }

    mtd const wrongField()->string
        where result from .other
    {
        return .text.toString()     // swc-expected-error {{strict_err_wrong_result}}
    }
}

// Right: there is one parameter to show.
func only(text: string, count: u64)->string => count ? text : ""

public func several(left, right: string)->string     // swc-expected-error {{strict_err_wrong_result}}
{
    return left.count ? left : right
}

// Right.
func longest(left, right: string)->string
    where result from left or right => left.count > right.count ? left : right

func fromNothing(text: string)->string
    where result from nothing
{
    return text     // swc-expected-error {{strict_err_wrong_result}}
}

// Right: a constant ends with the program.
func constant(text: string)->string
    where result from nothing
{
    discard text
    return "constant"
}
