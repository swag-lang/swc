#global #[Swag.StrictSafety]
#global public
using Core

// What a function just allocated is seen by nobody else, also through the methods of its owner.

struct Counter
{
    value: u32
    total: u32
}

// Right: nobody else has the new storage.
func writesNewStorage(value: u32)->Own!{Counter}
    where never writes
{
    var result = Own!{Counter}.create(Counter{value, 0})
    result.getMutable().total = value
    return result
}
