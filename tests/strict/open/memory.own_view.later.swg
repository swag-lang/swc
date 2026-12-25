#global #[Swag.StrictSafety]
#global public
using Core

// Question of design.safety.004: an object has a view of a part of itself, and a method that ends this part gives the view a new value.
// The caller cannot know it, and the object is refused from there.

struct Cursor
{
    bytes: Array!{u8}

    #[Swag.View]
    place: maybe *u8
}

impl Cursor
{
    mtd grow()
        where ends .bytes
    {
        .bytes.add(1_u8)
        .place = null
    }

    // Wrong: the field still shows the old block at the end.
    mtd growsAndLeaves()
        where ends .bytes
    {
        .bytes.add(1_u8)     // swc-expected-error {{strict_err_escaping_view}}
    }
}

// Right: 'grow' leaves no view that ended in the object.
func reads(cursor: *Cursor)->u8
    where ends cursor.bytes
{
    cursor.grow()
    return cursor.place ? deref cursor.place : 0
}
