#global #[Swag.StrictSafety]
#global public
using Core

// What a function just allocated is seen by nobody else, also through the methods of its owner.

struct Counter
{
    value: u32
    total: u32
}

struct Link
{
    #[Swag.View]
    counter: *Counter
}

func writesWhatItReceived(held: *Own!{Counter})
    where never writes
{
    held.getMutable().total = 1     // swc-expected-error {{strict_err_effect}}
}

func writesOneOfTwo(held: *Own!{Counter}, isNew: bool)->Own!{Counter}
    where result from nothing
    where never writes
{
    var made  = Own!{Counter}.create(Counter{0, 0})
    let place = isNew ? made.getMutable() : held.getMutable()
    place.total = 1     // swc-expected-error {{strict_err_effect}}
    return made
}

func writesThroughWhatItHolds(counter: *Counter)->Own!{Link}
    where never writes
    where result from counter
{
    var result = Own!{Link}.create(Link{counter})
    result.getMutable().counter.total = 1     // swc-expected-error {{strict_err_effect}}
    return result
}

// Right: nobody else has the new storage.
func writesNewStorage(value: u32)->Own!{Counter}
    where never writes
{
    var result = Own!{Counter}.create(Counter{value, 0})
    result.getMutable().total = value
    return result
}

// Right.
func writesTwice(value: u32)->Own!{Counter}
    where never writes
{
    var result = Own!{Counter}.create(Counter{value, 0})
    let place  = result.getMutable()
    for i in 4_u32
    {
        place.total += #wrap i
    }

    place.value = place.total
    return result
}
