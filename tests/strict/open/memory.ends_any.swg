#global #[Swag.StrictSafety]
#global private
using Core

// `ends any` reaches every object of a type, whatever the path.

struct Wnd
{
    title: String
    items: Array!{u32}
}

func runFrame()
    where ends any Wnd {}

func trimItems()
    where ends any Wnd.items {}

func heldAcross(window: *Wnd)
    where ends any Wnd
{
    runFrame()
    discard window.title.length     // swc-expected-error {{strict_err_ended_view}}
}

func innerHeldAcross(window: *Wnd)
    where ends any Wnd
{
    let title = window.title.toString()
    runFrame()
    discard title.count     // swc-expected-error {{strict_err_ended_view}}
}

func fieldHeldAcross(window: *Wnd)
    where ends any Wnd.items
{
    let items = window.items.toSlice()
    trimItems()
    discard items.count     // swc-expected-error {{strict_err_ended_view}}
}

public func silently()
{
    runFrame()     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: only the items end, and not the window nor its title.
func otherField(window: *Wnd)
    where ends any Wnd.items
{
    let title = window.title.toString()
    trimItems()
    discard title.count
}

// Right: nothing of a window is read after the call.
func finished(window: *Wnd)
    where ends any Wnd
{
    discard window.title.length
    runFrame()
}
