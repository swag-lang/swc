#global #[Swag.StrictSafety]
#global public
using Core

// A call through a function type or an interface follows the clauses that this type says, so what does more is refused where it
// is converted or declared.

struct Wnd
{
    title: String
}

func clearTitle(window: *Wnd)
    where ends window.title
{
    window.title.clear()
}

func readTitle(window: *Wnd)
{
    discard window.title.toString()
}

func apply(window: *Wnd, body: func(*Wnd))
{
    body(window)
}

interface IHandler
{
    mtd handle(window: *Wnd)
}

struct Reader {}

struct Cleaner {}

// Right.
impl IHandler for Reader
{
    mtd impl handle(window: *Wnd)
    {
        discard window.title.toString()
    }
}

impl IHandler for Cleaner
{
    mtd impl handle(window: *Wnd)     // swc-expected-error@+0..+3 {{strict_err_missing_clause}}
        where ends window.title
    {
        window.title.clear()
    }
}

func converts(window: *Wnd)
{
    apply(window, ref clearTitle)     // swc-expected-error {{strict_err_missing_clause}}
}

// Right.
func convertsReader(window: *Wnd)
{
    apply(window, ref readTitle)
}

// Right: the interface ends nothing.
func heldAcross(window: *Wnd, handler: IHandler)
{
    let title = window.title.toString()
    handler.handle(window)
    discard title.count
}
