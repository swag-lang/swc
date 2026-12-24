#global #[Swag.StrictSafety]
#global private
using Core

// Right: 'drops T' says what the end of a parameter of this type does, as it says it for the value that it replaces.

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

struct Cell!{T}
{
    value: T
}

impl Cell
{
    mtd set(value: #move T)
        where ends .value
        where drops T
    {
        .value = #move value
    }
}

func replaces()
{
    var name  = String.from("a")
    var other = String.from("b")
    var cell  = Cell!{Cleaner}{Cleaner{ref name}}
    cell.set(Cleaner{ref other})
}

func readAfter()
{
    var name  = String.from("a")
    var other = String.from("b")
    let text  = name.toString()
    var cell  = Cell!{Cleaner}{Cleaner{ref name}}
    cell.set(Cleaner{ref other})
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
