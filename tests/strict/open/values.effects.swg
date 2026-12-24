#global #[Swag.StrictSafety]
#global public
using Core

// A function does not do what it says that it never does, nor calls what can do it.

var g_Total: Swag.AtomicValue!{u32}

func allocates()
    where never allocates
{
    var list: Array!{u32}
    list.add(1)     // swc-expected-error {{strict_err_effect}}
}

func mayPanic(values: [..] const u32, index: u64)->u32
    where never panics
{
    return values[index]     // swc-expected-error {{strict_err_effect}}
}

func mayDivideByZero(value, by: u32)->u32
    where never panics
{
    return value / by     // swc-expected-error {{strict_err_effect}}
}

func says(value: u32)->u32 => value + 1

func callsWhatMayPanic(value: u32)->u32
    where never panics
{
    return says(value)     // swc-expected-error {{strict_err_effect}}
}

func recurses(depth: u32)->u32
    where never recurses
{
    return depth ? recurses(depth - 1) : 0     // swc-expected-error {{strict_err_effect}}
}

func varies()->u32
    where never varies
{
    return g_Total.load()     // swc-expected-error {{strict_err_effect}}
}

func waits(group: *Swag.TaskGroup)
    where never waits
{
    group.wait()     // swc-expected-error {{strict_err_effect}}
}

func locks(lock: *Swag.Mutex)
    where never locks
{
    Swag.scopedLock(lock)     // swc-expected-error {{strict_err_effect}}
}

// Right: the test shows the index.
func tested(values: [..] const u32, index: u64)->u32
    where never panics => index < values.count ? values[index] : 0

// Right.
func wraps(value: u32)->u32
    where never panics
    where never allocates
    where never locks => value + #wrap 1

// Right: the loop knows its bound.
func sums(values: [..] const u32)->u32
    where never panics
{
    var sum = 0_u32
    for value in values
    {
        sum += #wrap value
    }

    return sum
}
