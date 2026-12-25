#global #[Swag.StrictSafety]
#global private
using Core

// The end of a moved parameter does what the end of each of its parts does.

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

struct Pair
{
    first: Cleaner
    size:  u32
}

func takesPair(pair: #move Pair)
{
    discard pair.size
}

func inside()
{
    var name = String.from("a")
    let text = name.toString()
    takesPair(Pair{Cleaner{ref name}, 1})
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// The parameter had something else to show: the caller does not know this one.
public func putsAnother(cleaner: #move Cleaner, name: *String)
{
    var mine = #move cleaner
    mine.text = name     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: it is still what the caller gave.
public func movesOut(cleaner: #move Cleaner)
{
    var mine = #move cleaner
    discard mine.text
}

public func gives(cleaner: #move Cleaner)->Cleaner
{
    return #move cleaner
}

func takesList(all: #move Array!{Cleaner})
{
    discard all.count
}

func aList()
{
    var name = String.from("a")
    let text = name.toString()
    var all: Array!{Cleaner}
    all.add(Cleaner{ref name})
    takesList(#move all)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
