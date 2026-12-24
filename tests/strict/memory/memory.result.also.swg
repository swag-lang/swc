#global #[Swag.StrictSafety]
#global private
using Core

// The result shows nothing that the signature does not say, even when it can also show what it says.

struct Two
{
    one: String
    two: String
}

public func byAnAssignment(left, right: string)->string
    where result from left
{
    var text = left
    if left.count == 0
    {
        text = right
    }

    return text     // swc-expected-error {{strict_err_wrong_result}}
}

public func byAChoice(left, right: string)->string
    where result from left => left.count ? left : right     // swc-expected-error {{strict_err_wrong_result}}

public func inALoop(left, right: string)->string
    where result from left
{
    var text = left
    for i in 3
    {
        if i == 1
        {
            text = right
        }
    }

    return text     // swc-expected-error {{strict_err_wrong_result}}
}

public func otherField(two: *Two)->string
    where result from two.one
{
    var text = two.one.toString()
    if text.count == 0
    {
        text = two.two.toString()
    }

    return text     // swc-expected-error {{strict_err_wrong_result}}
}

public func ofAnOwner(two: *Two, text: string)->string
    where result from text
{
    var found = text
    if text.count == 0
    {
        found = two.one.toString()
    }

    return found     // swc-expected-error {{strict_err_wrong_result}}
}

// Right: the signature says both.
public func bothSaid(left, right: string)->string
    where result from left or right => left.count ? left : right

// Right: the constant shows nothing.
public func orAConstant(text: string)->string
{
    var found = text
    if text.count == 0
    {
        found = "none"
    }

    return found
}
