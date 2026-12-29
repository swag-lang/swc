#global #[Swag.StrictSafety]
#global private
using Core

// The clauses of a foreign function count, also when it says its calling convention.

#[Swag.Foreign("c", callconv: Swag.CallConv.C)]
func openIt(name: maybe [*] const u16, last: *u32)->maybe [*] const void
    where result from nothing

#[Swag.Foreign("c")]
func openPlain(name: maybe [*] const u16, last: *u32)->maybe [*] const void
    where result from nothing

internal func opens(name: maybe [*] const u16, last: *u32)->maybe [*] const void
    where result from nothing
{
    #[Swag.Trusted("The system writes one number")]
    {
        return openIt(name, last)
    }
}

internal func opensPlain(name: maybe [*] const u16, last: *u32)->maybe [*] const void
    where result from nothing
{
    #[Swag.Trusted("The system writes one number")]
    {
        return openPlain(name, last)
    }
}

// Wrong: a foreign function needs trust also when it does not say its calling convention.
internal func opensUntrusted(name: maybe [*] const u16, last: *u32)->maybe [*] const void
    where result from nothing
{
    return openPlain(name, last)     // swc-expected-error {{strict_err_untrusted_operation}}
}

#[Swag.Macro]
func openInPlace(name: maybe [*] const u16, last: *u32)->maybe [*] const void
    where result from nothing
{
    return openPlain(name, last)     // swc-expected-error {{strict_err_untrusted_operation}}
}

internal func opensThroughAMacro(name: maybe [*] const u16, last: *u32)->maybe [*] const void
    where result from nothing
{
    return openInPlace(name, last)
}

#[Swag.Foreign("c", callconv: Swag.CallConv.C)]
func nextOf(name: *const u8, last: *const u32)->*const u32
    where result from last

// Wrong: the clause of the foreign function says what its result shows.
internal func nextUnsaid(name: *const u8, last: *const u32)->*const u32
    where result from name
{
    #[Swag.Trusted("The system reads two numbers")]
    {
        return nextOf(name, last)     // swc-expected-error {{strict_err_wrong_result}}
    }
}

internal func nextSaid(name: *const u8, last: *const u32)->*const u32
    where result from last
{
    #[Swag.Trusted("The system reads two numbers")]
    {
        return nextOf(name, last)
    }
}

struct Pair
{
    first, second: u64
}

#[Swag.Foreign("c", callconv: Swag.CallConv.C)]
func ofPair(pair: Pair, name: *const u8, last: *const u32)->*const u32
    where result from last

// Wrong: a value of two words takes two registers, so that nothing tells which address is which parameter.
internal func ofPairSaid(pair: Pair, name: *const u8, last: *const u32)->*const u32
    where result from last
{
    #[Swag.Trusted("The system reads the numbers")]
    {
        return ofPair(pair, name, last)     // swc-expected-error {{strict_err_wrong_result}}
    }
}
