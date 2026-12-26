#global #[Swag.StrictSafety]
#global public
using Core

// The clauses of a trusted function are believed. A trusted block inside a function hides nothing of what this one does.

var g_Count: Swag.AtomicValue!{u32}

#[Swag.Trusted("The count is only read by the tests")]
func countsInSilence()
    where never writes
{
    discard g_Count.add(1)
}

#[Swag.Trusted("The count is only read by the tests")]
func countsAloud()
{
    discard g_Count.add(1)
}

func blockHidesNothing()
    where never writes
{
    #[Swag.Trusted("The count is only read by the tests")]
    {
        discard g_Count.add(1)     // swc-expected-error {{strict_err_effect}}
    }
}

func callsAloud()
    where never writes
{
    countsAloud()     // swc-expected-error {{strict_err_effect}}
}

// Right.
func callsInSilence()
    where never writes
{
    countsInSilence()
}
