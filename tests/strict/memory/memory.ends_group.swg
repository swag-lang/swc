#global #[Swag.StrictSafety]
#global public
using Core

// `ends` with a group says each clause of the group, for the function and for its callers.

struct Wnd
{
    title: String
    items: Array!{u32}
}

struct Theme
{
    colors: Array!{u16}
}

struct Timer
{
    count: u32
}

#[Swag.EndsGroup]
func stopped()
    where ends any Timer
{}

#[Swag.EndsGroup]
func released()
    where ends any Wnd.items
    where ends any Theme
    where ends stopped
{}

namespace Inner
{
    // A group is found as any other name.
    #[Swag.EndsGroup]
    func closed()
        where ends any Wnd
    {}
}

func runFrame()
    where ends released {}

func close()
    where ends Inner.closed {}

func runTimers()
    where ends any Timer {}

func runThemes()
    where ends any Theme {}

func trimItems()
    where ends any Wnd.items {}

func heldAcross(theme: *Theme, timer: *Timer)
    where ends released
{
    runFrame()
    discard theme.colors.count     // swc-expected-error {{strict_err_ended_view}}
    discard timer.count           // swc-expected-error {{strict_err_ended_view}}
}

func fieldHeldAcross(window: *Wnd)
    where ends released
{
    let items = window.items.toSlice()
    let title = window.title.toString()
    runFrame()
    discard title.count
    discard items.count     // swc-expected-error {{strict_err_ended_view}}
}

func heldInNamespace(window: *Wnd)
    where ends Inner.closed
{
    close()
    discard window.title.length     // swc-expected-error {{strict_err_ended_view}}
}

func silently()
{
    runFrame()     // swc-expected-error {{strict_err_missing_clause}}
}

// The group does not say it.
func saysLess()
    where ends stopped
{
    close()     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: the group says each of them, and the whole list says the group.
func saysEach()
    where ends released
{
    runTimers()
    runThemes()
    trimItems()
}

func saysList()
    where ends any Wnd.items
    where ends any Theme
    where ends any Timer
{
    runFrame()
}

// A parameter of this name goes first.
func parameterFirst(released: *Theme)
    where ends released.colors
{
    released.colors.clear()
}

interface IPump
{
    mtd pump()
        where ends released
    mtd rest()
}

struct Loop
{
    count: u32
}

impl IPump for Loop
{
    mtd impl pump()
        where ends released
    {
        runFrame()
    }

    mtd impl rest()
    {
        runFrame()     // swc-expected-error {{strict_err_missing_clause}}
    }
}

func throughInterface(loop: IPump, timer: *Timer)
    where ends released
{
    loop.rest()
    discard timer.count
    loop.pump()
    discard timer.count     // swc-expected-error {{strict_err_ended_view}}
}

func each!{T}(value: *T)
    where ends released
{
    discard value
}

func throughGeneric(timer: *Timer, loop: *Loop)
    where ends released
{
    each(loop)
    discard timer.count     // swc-expected-error {{strict_err_ended_view}}
}

func run(work: func())
{
    work()
}

func throughFunction()
{
    run(ref runFrame)     // swc-expected-error {{strict_err_missing_clause}}
}

func throughClosure()
{
    run(func() { runFrame(); })     // swc-expected-error {{strict_err_missing_clause}}
}
