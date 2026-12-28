#global #[Swag.StrictSafety]
#global public
using Core

// A view of a variable of the function, kept in another variable, shows nothing of the caller.

struct Counter
{
    value: u32
}

struct Holder
{
    #[Swag.View]
    counter: *Counter
}

func throughTheCaller(counter: *Counter)
    where never writes
{
    let holder = Holder{counter}
    holder.counter.value = 1     // swc-expected-error {{strict_err_effect}}
}

func onceItShowsTheCaller(counter: *Counter)->u32
    where never writes
{
    var own: Counter
    var place = ref own
    for _ in 2
    {
        place.value = 1     // swc-expected-error {{strict_err_effect}}
        place       = counter
    }

    return own.value
}

// Right: the structure only shows a variable.
func throughAVariable()->u32
    where never writes
{
    var own: Counter
    let holder = Holder{ref own}
    holder.counter.value = 1
    return own.value
}

// Right: the write is before the pointer shows the caller.
func beforeItShowsTheCaller(counter: *Counter)->u32
    where never writes
{
    var own: Counter
    var place = ref own
    place.value = 1
    place       = counter
    return place.value
}
