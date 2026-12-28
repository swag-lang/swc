#global #[Swag.StrictSafety]
#global private
using Core

// What a closure captured goes with it: a value with its views, and what a closure without a known code shows.

struct Cursor
{
    text: string
}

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

func structByValue()
{
    var name   = String.from("a")
    let cursor = Cursor{name.toString()}
    let size   = func|cursor|()->u64 => cursor.text.count
    name.clear()
    discard size()     // swc-expected-error {{strict_err_ended_view}}
}

func copyOfUnknown()
{
    var name   = String.from("a")
    let text   = name.toString()
    let button = ending(ref name)
    let click  = unwrap button.onClick
    click()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func ownText()
{
    var name  = String.from("a")
    let text  = name.toString()
    let clear = func|ref name, text|() { name.clear()
        discard text.count }
    clear()     // swc-expected-error {{strict_err_shared_argument}}
}

func movedView()
{
    var name   = String.from("a")
    var cursor = Cursor{name.toString()}
    let size   = func|#move cursor|()->u64 => cursor.text.count
    name.clear()
    discard size()     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the view is taken again after the call.
func takenAfterACopy()
{
    var name   = String.from("a")
    let button = ending(ref name)
    let click  = unwrap button.onClick
    click()
    let text = name.toString()
    discard text.count
}
