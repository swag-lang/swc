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

func movesAPointer(values: [*] u32)->[*] u32
{
    return values + 1     // swc-expected-error {{strict_err_untrusted_operation}}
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

// Right: a slice knows its bound.
func bounded(values: [..] u32, index: u64)->u32 => values[index]

// Right: to something less precise.
func weaker(value: *u32)->*const u32 => value
