#global #[Swag.StrictSafety]
#global private
using Core

// Without the test of its overflow, an operation gives any number, and nothing is known of its operands after it. An index that comes from such a
// number still needs its own proof or its own test.

func readsOne(items: [..] const u64, index: u64)->u64
    where index < items.count => items[index]

func readsFour(items: *[4] const u64, index: u64)->u64
    where index < 4 => (deref items)[index]

#[Swag.Safety(.Overflow, false)]
func stepsBackUntested(items: *[4] const u64, i: u64)->u64
{
    return i < 4 ? readsFour(items, i - 1) : 0     // swc-expected-error {{strict_err_unproven_condition}}
}

#[Swag.Safety(.Overflow, false)]
func stepsUntested(items: [..] const u64, i: u64)->u64
{
    if i + 1 < items.count
    {
        return readsOne(items, i)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

#[Swag.Safety(.Overflow, false)]
func narrows(items: *[4] const u64, i: u64)->u64
{
    let k = cast(u8, i)
    return k < 4 ? readsFour(items, i) : 0     // swc-expected-error {{strict_err_unproven_condition}}
}

#[Swag.Safety(.Overflow, false)]
func doubles(items: *[4] const u64, i: u64)->u64
{
    if i * 2 < 8
    {
        return readsFour(items, i)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

#[Swag.Safety(.Overflow, false)]
func ofSigned(items: *[4] const u64, i: s64)->u64
{
    if i < 4
    {
        return readsFour(items, cast(u64, i))     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

#[Swag.Safety(.Overflow, false)]
func stays(items: *[4] const u64, i: u64)->u64
{
    let k = i & 3
    return readsFour(items, k)
}

#[Swag.Safety(.Overflow, false)]
func shifts(items: *[4] const u64, i: u64, n: u32)->u64
{
    let k = 1_u64 << n
    if i < k and k <= 4
    {
        return readsFour(items, i)
    }

    return 0
}
