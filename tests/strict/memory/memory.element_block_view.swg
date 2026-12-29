#global #[Swag.StrictSafety, Swag.NeverLocks]
#global private
using Core

struct Thing
{
    text: String
    view: maybe string
}

func direct(values: [..] Thing)
{
    if values.count > 1
    {
        values[0].view = values[1].text.toString()
    }
}

// `direct` gives an element a view of the block of another one.
func use()
{
    var things: [2] Thing
    things[1].text.append("abc")
    direct(things)
    things[1].text.append("a long text that makes the block of this string move somewhere else")
    if let seen = things[0].view     // swc-expected-error {{strict_err_ended_view}}
    {
        discard seen.count
    }
}

func wrapped(values: [..] Thing)
    where values keeps values
{
    direct(values)     // swc-expected-error {{strict_err_escaping_view}}
}

// Its callers take `wrapped` to move what it has, which is why it is refused above.
func useWrapped()
{
    var things: [2] Thing
    things[1].text.append("abc")
    wrapped(things)
}

func moveViews(values: [..] Thing)
    where values keeps values
{
    if values.count > 1
    {
        values[0].view = values[1].view
    }
}

// Right: the views only change places, as in a sort.
func moves(values: [..] Thing)
{
    moveViews(values)
}
