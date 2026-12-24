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
        if .parent
        {
            .value = cast(u32, .parent.name.length)     // swc-expected-error {{strict_err_ended_view}}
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
