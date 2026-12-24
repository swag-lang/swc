#global #[Swag.StrictSafety]
#global private
using Core

// A test that is turned off would make a mistake silent, so that `never panics` still asks for its proof.

func reads(items: *[4] const u64, index: u64)->u64
    where never panics
{
    #[Swag.Safety(.BoundCheck, false)]
    return (deref items)[index]     // swc-expected-error {{strict_err_effect}}
}

func readsInside(items: *[4] const u64, index: u64)->u64
    where never panics => helper(items, index)     // swc-expected-error {{strict_err_effect}}

func helper(items: *[4] const u64, index: u64)->u64
{
    #[Swag.Safety(.All, false)]
    {
        return (deref items)[index]
    }
}

// Right: the test always passes.
func reads(items: *[4] const u64)->u64
    where never panics
{
    #[Swag.Safety(.BoundCheck, false)]
    return (deref items)[2]
}

// Right: trusted code answers for what it leaves out.
func readsTrusted(items: *[4] const u64, index: u64)->u64
    where never panics
{
    if index < 4
    {
        #[Swag.Trusted("'index' was tested above"), Swag.Safety(.BoundCheck, false)]
        return (deref items)[index]
    }

    return 0
}
