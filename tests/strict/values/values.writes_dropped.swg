#global #[Swag.StrictSafety]
#global public
using Core

// A generic function that `drops T` can end a value in place and promise `never writes`: what this end writes is for its callers.

struct Limits
{
    count: u32
}

struct Loud
{
    text: String
    #[Swag.View]
    limits: *Limits
}

impl Loud
{
    mtd opDrop() { .limits.count = 0; }
}

struct Thing
{
    text: String
    list: Array!{String}
}

func releases!{T}(value: *T)
    where ends value
    where drops T
    where never writes
{
    #[Swag.Trusted("The caller gives the value up")]
    {
        Swag.drop(value)
    }
}

func releasesAndCounts!{T}(value: *T, limits: *Limits)
    where ends value
    where drops T
    where never writes
{
    #[Swag.Trusted("The caller gives the value up")]
    {
        Swag.drop(value)
    }
    limits.count += 1     // swc-expected-error {{strict_err_effect}}
}

func releasesAnother!{T}(value: *T, thing: *Thing)
    where ends value
    where ends thing
    where drops T
    where never writes
{
    #[Swag.Trusted("The caller gives the value up")]
    {
        Swag.drop(value)
        Swag.drop(thing)     // swc-expected-error {{strict_err_effect}}
    }
}

// Right: `drops T` tells that any value of this type can end.
func releasesInSilence!{T}(value: *T)
    where drops T
    where never writes
{
    #[Swag.Trusted("The caller gives the value up")]
    {
        Swag.drop(value)
    }
}

func readsWhatEnded(value: *Thing)->u64
    where drops Thing
{
    let list = value.list.toSlice()
    releasesInSilence(value)
    return list.count     // swc-expected-error {{strict_err_ended_view}}
}

func needsSome(limits: *const Limits)
    where limits.count != 0
{
    discard limits
}

func forgetsWhatItKnew(value: *Loud, limits: *Limits)
    where ends value
    where drops Loud
{
    if limits.count != 0
    {
        releases(value)
        needsSome(limits)     // swc-expected-error {{strict_err_unproven_condition}}
    }
}

func uses(number: *u32, another, silent: *Thing, limits: *Limits)
    where ends number
    where ends another
    where ends silent
    where drops Thing
{
    releasesAndCounts(number, limits)
    releasesAnother(number, another)
    releasesInSilence(silent)
}

// Right: the end of a text and of a list writes nothing that others see.
func keepsWhatItKnows(value: *Thing, limits: *Limits)
    where ends value
    where drops Thing
{
    if limits.count != 0
    {
        releases(value)
        needsSome(limits)
    }
}
