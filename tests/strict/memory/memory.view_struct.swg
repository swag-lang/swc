#global #[Swag.StrictSafety]
#global private
using Core

// A struct with a view is a view itself, however deep the field is.

struct Cursor
{
    #[Swag.View]
    text: string = ""
}

struct Parser
{
    #[Swag.View]
    cursor: Cursor
    depth:  u32
}

func readsAfter()
{
    var name   = String.from("a")
    let cursor = Cursor{name.toString()}
    name.clear()
    discard cursor.text.count     // swc-expected-error {{strict_err_ended_view}}
}

func readsDeep()
{
    var name   = String.from("a")
    let parser = Parser{Cursor{name.toString()}, 1}
    let copy   = parser
    name.clear()
    discard copy.cursor.text.count     // swc-expected-error {{strict_err_ended_view}}
}

func ownsAView()->Own!{Cursor}
    where result from nothing
{
    let name = String.from("a")
    return Own!{Cursor}.create(Cursor{name.toString()})     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: the number of the same struct shows nothing.
func readsTheDepth()
{
    var name  = String.from("a")
    let depth = Parser{Cursor{name.toString()}, 1}.depth
    name.clear()
    discard depth
}

// Right: the struct shows a text that stays.
func readsBefore()
{
    var name   = String.from("a")
    let cursor = Cursor{name.toString()}
    discard cursor.text.count
    name.clear()
}
