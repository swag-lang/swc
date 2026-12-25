#global #[Swag.StrictSafety]
#global public
using Core

// Proposal of design.safety.004, which waits for the owner: a list that no signature shows needs no clause, and each call ends the views
// that a function has of it.

struct Timer
{
    name: String
}

struct Hidden
{
    #[Swag.View]
    run: maybe func||()

    private items: Array!{Timer}
}

struct Shown
{
    private items: Array!{Timer}
}

interface IRun
{
    mtd run();
}

struct Kept
{
    private items: Array!{Timer}
}

struct Cursor
{
    #[Swag.View]
    timer: maybe *Timer
}

struct App
{
    hidden: Hidden
    shown:  Shown
}

struct Window
{
    #[Swag.View]
    app: *App
}

impl Hidden
{
    // Right: nobody outside has a view of the list.
    mtd add(name: string)
    {
        .items.add(Timer{String.from(name)})
    }

    mtd walksWithAClosure()
    {
        for ref timer in .items
        {
            .run!()
            discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
        }
    }

    mtd walksWithAnInterface(what: IRun)
    {
        for ref timer in .items
        {
            what.run()
            discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
        }
    }

    mtd walksWithACallback(what: func||())
    {
        for ref timer in .items
        {
            what()
            discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
        }
    }
}

// Right: the same, through a window.
func addsBehindAView(window: *Window)
{
    window.app.hidden.add("a")
}

impl Shown
{
    // The result shows the list, so that its changes are said again.
    mtd first()->*Timer
        where .items.count != 0
        where result from me
    {
        return ref .items[0]
    }

    mtd add(name: string)
    {
        .items.add(Timer{String.from(name)})     // swc-expected-error {{strict_err_missing_clause}}
    }
}

func addsToTheShown(window: *Window)
{
    window.app.shown.add("a")
}

impl Kept
{
    // A field of a public type shows the list.
    mtd start(cursor: *Cursor)
        where .items.count != 0
        where cursor keeps me
    {
        cursor.timer = ref .items[0]
    }

    mtd add(name: string)
    {
        .items.add(Timer{String.from(name)})     // swc-expected-error {{strict_err_missing_clause}}
    }
}
