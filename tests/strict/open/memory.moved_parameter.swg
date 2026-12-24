#global #[Swag.StrictSafety]
#global private
using Core

// What a function receives with '#move' ends with the function, and does then what its type does.

struct Cleaner
{
    #[Swag.View]
    text: maybe *String
}

impl Cleaner
{
    mtd opDrop()
        where ends .text
    {
        if let text = .text
        {
            text.clear()
        }
    }
}

func takes(cleaner: #move Cleaner)
{
    discard cleaner.text
}

func endedByTheCallee()
{
    var name    = String.from("a")
    let text    = name.toString()
    var cleaner = Cleaner{ref name}
    takes(#move cleaner)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func temporary()
{
    var name = String.from("a")
    let text = name.toString()
    takes(Cleaner{ref name})
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

public func silently(cleaner: #move Cleaner)     // swc-expected-error@+0..+3 {{strict_err_missing_clause}}
{
    discard cleaner.text
}

// Right: the text ends nothing else.
func takesText(text: #move String)
{
    discard text.length
}

func otherValue()
{
    var name = String.from("a")
    let text = name.toString()
    takesText(String.from("b"))
    discard text.count
}
