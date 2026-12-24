#global #[Swag.StrictSafety]
#global private
using Core

// A handle is a number: it can be kept, and what it finds is a view.

struct Wnd
{
    title: String
}

struct Selection
{
    window: Handle!{Wnd}     // Right: it needs no mark
}

func heldAcrossTheRelease(table: *HandleTable!{Wnd}, windows: *Array!{Own!{Wnd}}, handle: Handle!{Wnd})
    where ends windows.buffer
    where ends any Wnd
{
    if let window = table.find(handle)
    {
        windows.clear()
        discard window.title.length     // swc-expected-error {{strict_err_ended_view}}
    }
}

// Right: the handle is looked for again.
func foundAgain(table: *HandleTable!{Wnd}, windows: *Array!{Own!{Wnd}}, handle: Handle!{Wnd})
    where ends windows.buffer
    where ends any Wnd
{
    if let window = table.find(handle)
    {
        discard window.title.length
    }

    windows.clear()
    if let window = table.find(handle)
    {
        discard window.title.length
    }
}
