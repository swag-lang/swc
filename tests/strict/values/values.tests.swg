#global #[Swag.StrictSafety]
#global public
using Core

// Each kind of test that stops a program, where the function says that nothing stops it.

func converts(value: u32)->u8
    where never panics
{
    return cast(u8, value)     // swc-expected-error {{strict_err_effect}}
}

func shifts(value, by: u32)->u32
    where never panics
{
    return value << by     // swc-expected-error {{strict_err_effect}}
}

func asserts(value: u32)
    where never panics
{
    Swag.assert(value != 0)     // swc-expected-error {{strict_err_effect}}
}

func unwraps(value: maybe *u32)->u32
    where never panics
{
    return deref (unwrap value)     // swc-expected-error {{strict_err_effect}}
}

func lastIndex(values: [..] const u32)->u64
    where never panics
{
    return values.count - 1     // swc-expected-error {{strict_err_effect}}
}

func oneTooFar(values: [..] const u32)->u32
    where never panics
{
    var sum = 0_u32
    for i in values.count
    {
        sum += #wrap values[i + 1]     // swc-expected-error {{strict_err_effect}}
    }

    return sum
}

func stops()
    where never panics
{
    unreachable     // swc-expected-error {{strict_err_effect}}
}

// Right: each test holds.
func inRange(values: [..] const u32, value, by: u32)->u32
    where never panics
{
    var sum = 0_u32
    for i in values.count where i != 0
    {
        sum += #wrap values[i - 1]
    }

    if by < 32 and value != 0
    {
        sum += #wrap 100 / value
        sum += #wrap value << by
    }

    return sum
}
