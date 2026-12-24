#global #[Swag.StrictSafety]
#global public
using Core

// `never writes` beside `drops T` says nothing of the end of `T`, which each caller adds for the real type.

struct Limits
{
    count: u32
}

struct Plain
{
    value: u32
}

struct Counted
{
    using base: Plain
    #[Swag.View]
    limits: *Limits
}

impl Counted
{
    mtd opDrop() { .limits.count = 0; }
}

func needsSome(limits: *const Limits)
    where limits.count != 0
{
    discard limits
}

func endsWhatWrites(limits: *Limits)
{
    if limits.count == 0
    {
        return
    }

    scope
    {
        var list: Array!{Counted}
        list.add(Counted{{1}, limits})
        if limits.count == 0
        {
            return
        }

        needsSome(limits)
    }

    needsSome(limits)     // swc-expected-error {{strict_err_unproven_condition}}
}

func made(limits: *Limits)->Array!{Counted}
    where result from limits
    where never writes
{
    var result: #returntype
    discard limits
    return result
}

func endsAnElementThatWrites(limits: *Limits)->u64
    where never writes
{
    let list = made(limits)
    return list.count     // swc-expected-error {{strict_err_effect}}
}

func actions()->Array!{Swag.MovedFunc!{func||()}}
    where result from nothing
    where never writes
{
    var result: #returntype
    return result
}

// The end of what a closure captured is not known.
func endsClosures()->u64
    where never writes
{
    let list = actions()
    return list.count     // swc-expected-error {{strict_err_effect}}
}

func hidesWhatWrites(limits: *Limits)->Own!{Plain}
    where result from limits
{
    return Own!{Plain}.create(Counted{{1}, limits})     // swc-expected-error {{strict_err_effect}}
}

func numbers()->Array!{u32}
    where result from nothing
    where never writes
{
    var result: #returntype
    return result
}

// Right: the end of a number writes nothing.
func endsNumbers()->u64
    where never writes
{
    let list = numbers()
    return list.count
}

// Right: what a test proved stays.
func keepsWhatItKnows(limits: *const Limits)
{
    if limits.count == 0
    {
        return
    }

    scope
    {
        let list: Array!{Plain}
        discard list.isEmpty()
    }

    needsSome(limits)
}

// Right: the owner has the type of what it holds.
func holdsWhatWrites(limits: *Limits)->Own!{Counted}
    where result from limits
{
    return Own!{Counted}.create(Counted{{1}, limits})
}
