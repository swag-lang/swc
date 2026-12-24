#global #[Swag.StrictSafety]
#global public
using Core

// A condition only reads: it is not in the program once it is proven.

var g_Count: Swag.AtomicValue!{u64}

func counts(value: u64)->bool
{
    g_Count.store(value)
    return true
}

func isKnown(value: u64)->bool
    where never writes => value != 3

func afterAWrite(value: u64)->u64
    where counts(value) => value     // swc-expected-error {{strict_err_unproven_condition}}

func afterARead(value: u64)->u64
    where isKnown(value) => value
