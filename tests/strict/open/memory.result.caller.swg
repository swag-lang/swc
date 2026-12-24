#global #[Swag.StrictSafety]
#global private
using Core

// The caller believes the signature, and not what the body does.

func use(text: string)->u64 => text.count

func pickLeft(left, right: string)->string
    where result from left
{
    discard right
    return left
}

func pickAny(left, right: string)->string
    where result from left or right => left.count ? left : right

func constant(text: string)->string
    where result from nothing
{
    discard text
    return "a"
}

func shownLeft()
{
    var left  = String.from("a")
    var right = String.from("b")
    let found = pickLeft(left.toString(), right.toString())
    left.clear()
    discard use(found)     // swc-expected-error {{strict_err_ended_view}}
}

func shownAny()
{
    var left  = String.from("a")
    var right = String.from("b")
    let found = pickAny(left.toString(), right.toString())
    right.clear()
    discard use(found)     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the result shows the other one.
func shownOther()
{
    var left  = String.from("a")
    var right = String.from("b")
    let found = pickLeft(left.toString(), right.toString())
    right.clear()
    discard use(found)
}

// Right: the result shows none of them.
func shownNothing()
{
    var text  = String.from("a")
    let found = constant(text.toString())
    text.clear()
    discard use(found)
}
