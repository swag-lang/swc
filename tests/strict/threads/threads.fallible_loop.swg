#global #[Swag.StrictSafety]
#global public
using Core

// A parallel loop whose body can fail is judged as another one, whatever catches its error and wherever it is.

func setFirst(values: [..] u8, value: u8) fail
{
    values[0] = value
}

func byTry(values: [..] u8) fail
    where lends values
{
    try parallel for |values| index in 8
    {
        try setFirst(values, cast(u8, index))     // swc-expected-error {{strict_err_shared_write}}
    }
}

func byCatch(values: [..] u8) fail
    where lends values
{
    catch parallel for |ref values| index in 8
    {
        try setFirst(values, cast(u8, index))     // swc-expected-error {{strict_err_shared_write}}
    } as e
    {
        fail e
    }
}

func byAssume(values: [..] u8)
    where lends values
{
    assume parallel for |values| index in 8
    {
        try setFirst(values, cast(u8, index))     // swc-expected-error {{strict_err_shared_write}}
    }
}

func inClosure(values: [..] u8)
    where lends values
{
    let run = func|values|()
    {
        assume parallel for |values| index in 8
        {
            try setFirst(values, cast(u8, index))     // swc-expected-error {{strict_err_shared_write}}
        }
    }

    run()
}

#[Swag.Inline]
func inlined(values: [..] u8) fail
    where lends values
{
    try parallel for |values| index in 8
    {
        try setFirst(values, cast(u8, index))     // swc-expected-error {{strict_err_shared_write}}
    }
}

func silently(values: [..] u8) fail
{
    let parts = Swag.partsOf(values, 4)
    try parallel for |parts| index in parts.count()     // swc-expected-error {{strict_err_missing_clause}}
    {
        try setFirst(parts[index], 1)
    }
}

// Right: each turn has its own part.
func byPart(values: [..] u8) fail
    where lends values
{
    let parts = Swag.partsOf(values, 4)
    catch parallel for |parts| index in parts.count()
    {
        try setFirst(parts[index], cast(u8, index))
    } as e
    {
        fail e
    }
}
