#global #[Swag.StrictSafety]
#global private
using Core

// 'pin' keeps an object alive for a block.

struct Wnd
{
    title: String
}

func runFrame()
    where ends any Wnd {}

func pinned(window: *Wnd)
    where ends any Wnd
{
    Swag.pin(window)
    {
        runFrame()
        discard window.title.length     // Right
    }

    discard window.title.length     // swc-expected-error {{strict_err_ended_view}}
}
