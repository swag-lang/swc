#global #[Swag.StrictSafety]
#global public
using Core

// A function can write what a caller gives it with `#move`, which this caller has no more.

func takesFrom(text: *String)->String
    where ends text
    where never writes
{
    return taken(#move deref text)     // swc-expected-error {{strict_err_effect}}
}

func needsText(text: *const String)
    where text.length != 0
{
    discard text
}

func forgetsWhatItGave(name: string)
{
    var text = String.from(name)
    if text.length != 0
    {
        discard taken(#move text)
        needsText(ref text)     // swc-expected-error {{strict_err_unproven_condition}}
    }
}

// Right.
func taken(text: #move String)->String
    where result from nothing
    where never writes
{
    var mine = #move text
    return mine
}

// Right: the text belongs to this function.
func takesItsOwn(name: string)->String
    where result from nothing
    where never writes
{
    var text = String.from(name)
    return taken(#move text)
}
