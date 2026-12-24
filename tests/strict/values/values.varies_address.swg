#global #[Swag.StrictSafety]
#global public
using Core

// The address of an object changes from run to run, so a value that comes from it does too.

var g_Count: Swag.AtomicValue!{u32}

func addressAsValue(value: *const u32)->u64
    where never varies => cast(u64, value)     // swc-expected-error {{strict_err_effect}}

func addressOfAVariable()->bool
    where never varies
{
    let value = 1_u32
    return cast(u64, ref value) % 64 == 0     // swc-expected-error {{strict_err_effect}}
}

func orderOfAddresses(a, b: *const u32)->bool
    where never varies => cast(u64, a) < cast(u64, b)     // swc-expected-error {{strict_err_effect}}

private func hidden(value: *const u32)->u64 => cast(u64, value)

func byAPrivate(value: *const u32)->u64
    where never varies => hidden(value)     // swc-expected-error {{strict_err_effect}}

func readsAnAtomic()->u32
    where never varies => g_Count.load()     // swc-expected-error {{strict_err_effect}}

// Right: whether two addresses are the same does not change.
func isSame(a, b: *const u32)->bool
    where never varies => a == b

// Right.
func readsWhatItShows(value: *const u32)->u32
    where never varies => deref value

// Right: the address only finds the element.
func readsAnElement(values: [..] const u32, index: u64)->u32
    where never varies => values[index]
