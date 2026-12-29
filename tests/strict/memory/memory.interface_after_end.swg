#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
using Core

// An object that an interface borrows can show the list of the one that borrows it: here two functions give the painter such an interface, and a
// function that knows neither of them cannot read through it after the list changed. A rule that would take an interface to never show this list
// would accept the last function.

interface IRender
{
    mtd first()->u32
}

struct Viewer
{
    #[Swag.View]
    seen: [..] const u32 = []
}

impl IRender for Viewer
{
    mtd impl first()->u32 => .seen.count != 0 ? .seen[0] : 0
}

struct Painter
{
    #[Swag.View]
    other: maybe IRender
    cmds:  Array!{u32}
}

func fill(painter: *Painter, viewer: *Viewer)
    where viewer keeps painter
{
    viewer.seen = painter.cmds.toSlice()
}

func link(painter: *Painter, viewer: *Viewer)
    where painter keeps viewer
{
    painter.other = viewer
}

func addThenRead(painter: *Painter)->u32
    where ends painter
{
    painter.cmds.add(1)     // swc-expected-error {{strict_err_ended_view}}
    if let other = painter.other     // swc-expected-error {{strict_err_ended_view}}
    {
        return other.first()
    }

    return 0
}
