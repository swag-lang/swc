#global #[Swag.StrictSafety]
#global private
using Core

// An 'opDrop' runs while the owner of the object ends, so what it reads through a link can have ended.

struct Parent
{
    name:  String
    child: Own!{Child}
}

struct Child
{
    #[Swag.View]
    parent: maybe *Parent     // The fields end in the reverse order, or this one first: nothing says it
    value:  u32
}

impl Child
{
    mtd opDrop()
    {
        if .parent     // swc-expected-error {{strict_err_ended_view}}
        {
            .value = cast(u32, .parent.name.length)
        }
    }
}

struct Silent
{
    #[Swag.View]
    parent: maybe *Parent
    value:  u32
}

// Right: it only touches what it owns.
impl Silent
{
    mtd opDrop()
    {
        .value = 0
    }
}

// Wrong: the same in a method that the end calls.
struct Counted
{
    #[Swag.View]
    owner: *CountedList
    value: u32
}

struct CountedList
{
    items: Array!{Own!{Counted}}
    total: u32
}

impl Counted
{
    private mtd leave()
    {
        .value = .owner.total
    }

    mtd opDrop()
    {
        .leave()     // swc-expected-error {{strict_err_ended_view}}
    }
}

// Right: a log owns no writer, so that the writer always ends first.
struct Log
{
    lines: Array!{String}
}

struct Writer
{
    #[Swag.View]
    log:   *Log
    count: u64
}

impl Writer
{
    mtd opDrop()
    {
        .count = .log.lines.count
    }
}
