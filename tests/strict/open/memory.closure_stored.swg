#global #[Swag.StrictSafety]
#global private
using Core

// A closure that somebody stored can end what it captured, when a call runs it from the object that has it.

struct Button
{
    #[Swag.View]
    onClick: maybe func||()
}

func ending(name: *String)->Button
    where result from name
{
    return Button{func|name|() { name.clear(); }}     // swc-expected-error {{strict_err_stored_capture}}
}

func click(button: *const Button)
{
    if button.onClick
    {
        button.onClick()
    }
}

func runs(action: func||())
{
    action()
}

func inAField()
{
    var name   = String.from("a")
    let text   = name.toString()
    let button = ending(ref name)
    click(ref button)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func asAnArgument()
{
    var name   = String.from("a")
    let text   = name.toString()
    let button = ending(ref name)
    let click  = unwrap button.onClick
    runs(click)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func insideAnother()
{
    var name   = String.from("a")
    let text   = name.toString()
    let button = ending(ref name)
    let click  = unwrap button.onClick
    runs(func|const click|() { click(); })
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

struct Panel
{
    name:     String
    #[Swag.View]
    onChange: maybe func||()
}

// The handler can have captured the panel that calls it.
func ownHandler(panel: *Panel)
{
    let text = panel.name.toString()
    if panel.onChange
    {
        panel.onChange()
    }

    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the view is taken after the call.
func takenAfter()
{
    var name   = String.from("a")
    let button = ending(ref name)
    click(ref button)
    let text = name.toString()
    discard text.count
}
