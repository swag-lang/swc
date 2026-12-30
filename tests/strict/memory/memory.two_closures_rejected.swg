#global #[Swag.StrictSafety]
#global private
using Core

// A call through the copy can affect either of the captured variables.

func eitherClosure(isFirst: bool)
{
    var name  = String.from("a")
    var other = String.from("b")
    let text  = name.toString()
    let one   = func|ref name|() { name.clear() }
    let two   = func|ref other|() { other.clear() }
    var last  = two
    if isFirst
    {
        last = one
    }

    last()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// The same effects apply when the closure goes through another copy.
func throughAnotherCopy(isFirst: bool)
{
    var name  = String.from("a")
    var other = String.from("b")
    let text  = name.toString()
    let one   = func|ref name|() { name.clear() }
    let two   = func|ref other|() { other.clear() }
    var last  = two
    if isFirst
    {
        last = one
    }

    let copied = last
    copied()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// A full copy checks the source even when the destination is never read.
func copyEndedCapture(again: bool)
{
    var owner = String.from("owned")
    let view = owner.toString()
    let action = func|view|() { discard view.count }
    owner.clear()
    var copied = action     // swc-expected-error {{strict_err_ended_view}}
    if again
    {
        copied = action
    }
}
