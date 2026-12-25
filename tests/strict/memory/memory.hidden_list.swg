#global #[Swag.StrictSafety]
#global public
using Core

// A list that no signature shows needs no clause, and each call that can come back to the module ends the views that a function has of it.

struct Timer
{
    name: String
}

struct Runner
{
    #[Swag.View]
    run: maybe func||()
}

struct Hidden
{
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

    mtd holdsAcrossAStoredClosure(runner: *const Runner)
        where .items.count != 0
    {
        let timer = ref .items[0]
        runner.run!()
        discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
    }

    mtd walksWithAnInterface(what: IRun)
    {
        for ref timer in .items     // swc-expected-error {{strict_err_ended_view}}
        {
            what.run()
            discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
        }
    }

    mtd walksWithACallback(what: func||())
    {
        for ref timer in .items     // swc-expected-error {{strict_err_ended_view}}
        {
            what()
            discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
        }
    }

    // Right: the view is taken again after each of them.
    mtd takesAgain(runner: *const Runner, what: func||(), object: IRun)
    {
        for i in .items.count
        {
            runner.run!()
            what()
            object.run()
            if i < .items.count
            {
                discard .items[i].name.length
            }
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
