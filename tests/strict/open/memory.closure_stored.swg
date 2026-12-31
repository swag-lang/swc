#global #[Swag.StrictSafety]
#global private
using Core

// An unknown callback in a field can capture the object that calls it.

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
