#global #[Swag.StrictSafety]
#global private
using Core

// A place that belongs to the caller always has a value again when the function ends.

struct Thing
{
    value: u32
}

struct Box
{
    thing: Own!{Thing}
}

func leavesAHole(box: *Box)->Own!{Thing}
    where ends box.thing
{
    return #move box.thing     // swc-expected-error {{strict_err_moved_value}}
}

// Right: it receives another value first.
func swaps(box: *Box, thing: #move Own!{Thing})->Own!{Thing}
    where ends box.thing
{
    var old = #move box.thing
    box.thing = #move thing
    return old
}
