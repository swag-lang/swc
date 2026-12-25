#global #[Swag.StrictSafety]
using Core

// A slice without a mark is a view, also in a struct that owns something else: the object that ends leaves it alone, and only a clause
// lets a function end what it shows.

struct Named
{
    #[Swag.Owns]
    count: maybe *u64
    name:  maybe [..] u8
}

impl Named
{
    mtd opDrop()
        where ends .count
    {
        if .count
        {
            Memory.delete(.count)
        }
    }

    // Right: the name is elsewhere, and what the object owns can end.
    mtd reset()
        where ends .count
    {
        if .count
        {
            Memory.delete(.count)
            .count = null
        }
    }
}

struct Releasing
{
    bytes: maybe [..] u8
}

impl Releasing
{
    // Wrong: the slice belongs to something else.
    mtd opDrop()
    {
        if .bytes
        {
            Memory.delete(ref .bytes[0])     // swc-expected-error {{strict_err_missing_clause}}
        }
    }
}

func readsAfter(bytes: [..] u8)->u8
{
    var named = Named{name: bytes}
    named.reset()
    return (named.name orelse bytes)[0]
}
