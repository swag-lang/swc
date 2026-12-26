#global #[Swag.StrictSafety]
#global private
using Core

// The end of a value runs the code of its type, which can run a closure that the value has.

struct Panel
{
    tag: u64
    #[Swag.View]
    onClose: maybe func||()
}

impl Panel
{
    mtd opDrop()
    {
        if .onClose
        {
            .onClose()
        }
    }
}

struct Desk
{
    panels: Array!{Panel}
}

struct Floor
{
    desks: Array!{Desk}
}

func atTheEndOfItsScope()
{
    var name = String.from("a")
    let text = name.toString()
    if text.count != 7
    {
        var panel: Panel
        panel.onClose = func|ref name|() { name.clear(); }
    }
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func replacedByAnother()
{
    var name = String.from("a")
    let text = name.toString()
    var panel: Panel
    panel.onClose = func|ref name|() { name.clear(); }
    panel         = {tag: 1}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// The caller only empties the list: the code of each element runs in the function that it calls.
func empties(floor: *Floor)
    where ends floor.desks
{
    floor.desks.clear()
}

func byTheListOfAList()
{
    var name = String.from("a")
    let text = name.toString()
    var floor: Floor
    var desk:  Desk
    desk.panels.add({tag: 1, onClose: func|ref name|() { name.clear(); }})     // swc-expected-error {{strict_err_escaping_view}}
    floor.desks.add(#move desk)     // swc-expected-error {{strict_err_ended_view}} {{strict_err_escaping_view}}
    empties(ref floor)     // swc-expected-error {{strict_err_shared_argument}}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
