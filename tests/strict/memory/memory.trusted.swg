#global #[Swag.StrictSafety]
#global private
using Core

// Some operations are only for a block that somebody read.

struct Header
{
    size: u32
}

func indexesWithoutBound(values: [*] u32, index: u64)->u32
{
    return values[index]     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Right: only the access needs the bound.
func movesAPointer(values: [*] u32)->[*] u32
{
    return values + 1
}

func fromANumber(address: u64)->*u32
    where result from nothing
{
    return cast(*u32, address)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func fromAnotherType(bytes: *u8)->*Header
{
    return cast(*Header, cast(*void, bytes))     // swc-expected-error {{strict_err_untrusted_operation}}
}

func withoutConst(value: *const u32)
{
    deref cast #unconst (*u32, value) = 1     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Right: the block says why.
func trusted(values: [*] u32, count, index: u64)->u32
{
    Swag.assert(index < count)

    #[Swag.Trusted("'count' is the number of 'values', and 'index' was just compared with it")]
    {
        return values[index]
    }
}

// Right: the reason covers the body of a generic function too, and not only its parameters.
#[Swag.Trusted("The caller gives 'Count' values")]
func trustedGeneric!{Count: u64}(values: [*] const u32)->Array!{u32}
{
    var result: Array!{u32}
    result.add(values[Count - 1])
    return result
}

func usesGeneric(values: [4] u32)->u64
{
    #[Swag.Trusted("'values' is an array of exactly four elements")]
    {
        return trustedGeneric!{4}(values.buffer).count
    }
}

// Right: a slice knows its bound.
func bounded(values: [..] u32, index: u64)->u32 => values[index]

// Right: to something less precise.
func weaker(value: *u32)->*const u32 => value

// Right: the braces of a result that the signature writes are not those of the body.
#[Swag.Trusted("The caller gives two values")]
func trustedPair(values: [*] const u32)->struct {first, second: u32}
{
    return {values[0], values[1]}
}

// Wrong: the reason ends with the body of its own function.
func untrustedPair(values: [*] const u32)->struct {first: u32}
{
    return {values[0]}     // swc-expected-error {{strict_err_untrusted_operation}}
}
