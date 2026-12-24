#global #[Swag.StrictSafety]
#global public
using Core

// Two functions that both deny it can still call each other: the circle shows in none of them.

func first(depth: u32)->u32
    where never recurses
{
    return depth ? second(depth - 1) : 0     // swc-expected-error {{strict_err_effect}}
}

func second(depth: u32)->u32
    where never recurses
{
    return depth ? first(depth - 1) : 0     // swc-expected-error {{strict_err_effect}}
}

// Right: nothing comes back to it.
func leaf(value: u32)->u32
    where never recurses => value + 1

// Right.
func outside(value: u32)->u32
    where never recurses => leaf(value)
