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

// Not yet refused: `direct` gives an element a view of the block of another one (design.safety.022).
func use()
{
    var things: [2] Thing
    things[1].text.append("abc")
    direct(things)
    things[1].text.append("a long text that makes the block of this string move somewhere else")
    if let seen = things[0].view
    {
        discard seen.count
    }
}
