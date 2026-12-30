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
    return Button{func|name|() { name.clear() }}     // swc-expected-error {{strict_err_stored_capture}}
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
    runs(func|const click|() { click() })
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

// Right: making the closure does not run it.
func madeQuietly()
{
    var name   = String.from("a")
    let text   = name.toString()
    let button = ending(ref name)
    discard button.onClick
    discard text.count
}

// Right: running the closure cannot end the text of an unrelated owner.
func unrelated()
{
    var name   = String.from("a")
    var other  = String.from("b")
    let text   = other.toString()
    let button = ending(ref name)
    click(ref button)
    discard text.count
}
