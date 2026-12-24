#global #[Swag.StrictSafety]
#global private
using Core

// A value read from an atomic does not decide of what is stored in it: another task can write between the two.

func addsInTwoSteps(total: *Swag.AtomicValue!{u32})
{
    let seen = total.load()
    total.store(seen + 1)     // swc-expected-error {{strict_err_stale_value}}
}

func storesTheLargest(total: *Swag.AtomicValue!{u32}, value: u32)
{
    if total.load() < value
    {
        total.store(value)     // swc-expected-error {{strict_err_stale_value}}
    }
}

// Right: one operation.
func adds(total: *Swag.AtomicValue!{u32})
{
    total.add(1)
}

// Right: it starts again when another task wrote.
func largest(total: *Swag.AtomicValue!{u32}, value: u32)
{
    var seen = total.load()
    while seen < value
    {
        let found = total.compareExchange(seen, value)
        if found == seen
        {
            break
        }

        seen = found
    }
}

// Right: another atomic.
func copies(source, target: *Swag.AtomicValue!{u32})
{
    target.store(source.load())
}
