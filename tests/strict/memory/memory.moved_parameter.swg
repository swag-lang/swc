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

// Right: '#move' says it already.
public func silently(cleaner: #move Cleaner)
{
    discard cleaner.text
}

public func callsAnother(cleaner: #move Cleaner)
{
    takes(#move cleaner)
}

// The end of the value is not what the body does to what the value shows.
public func clearsIt(cleaner: #move Cleaner)
{
    if let text = cleaner.text
    {
        text.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }
}

func endedByAnotherSource()
{
    var name = String.from("a")
    let text = name.toString()
    callsAnother(Cleaner{ref name})
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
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
