#global #[Swag.StrictSafety]
#global private
using Core

// A view that goes from a place of a parameter to another one of the same parameter: where the callers know it without a clause.

struct Record
{
    #[Swag.View]
    text: string
}

struct Ring
{
    public list: Array!{Record}
    public #[Swag.View]
    shown: string
    #[Swag.View]
    first: string
    #[Swag.View]
    last: string
}

// Right: the elements of a list can change places in each call that writes there.
internal func swaps(list: *Array!{Record})
{
    #[Swag.Trusted("The list has two elements")]
    {
        let buffer = unwrap list.buffer
        let first  = buffer[0]
        buffer[0] = buffer[1]
        buffer[1] = first
    }
}

// Right: so do those of a list inside the parameter.
internal func swapsInside(ring: *Ring)
{
    #[Swag.Trusted("The list has two elements")]
    {
        let buffer = unwrap ring.list.buffer
        let first  = buffer[0]
        buffer[0] = buffer[1]
        buffer[1] = first
    }
}

// Wrong: a field that everyone sees receives what an element shows.
internal func shows(ring: *Ring)
{
    #[Swag.Trusted("The list has an element")]
    {
        let buffer = unwrap ring.list.buffer
        ring.shown = buffer[0].text     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Right: no strict code calls it, and another module sees two hidden fields as the whole object.
internal func turnsUnasked(ring: *Ring)
{
    ring.last = ring.first
}

// Wrong: strict code of this module calls it.
internal func turnsAsked(ring: *Ring)
{
    ring.last = ring.first     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: the clause says it.
internal func turnsSaid(ring: *Ring)
    where ring.last keeps ring.first
{
    ring.last = ring.first
}

// Wrong: a visible field is an end of the move, and no caller has to be in this module.
internal func hides(ring: *Ring)
{
    ring.last = ring.shown     // swc-expected-error {{strict_err_missing_clause}}
}

func calls(ring: *Ring)
{
    swaps(ref ring.list)
    swapsInside(ring)
    shows(ring)
    turnsAsked(ring)
    turnsSaid(ring)
}
