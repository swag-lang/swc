#global #[Swag.StrictSafety]
#global export

// Swaps the values that `x` and `y` point to.
//
// The values are relocated rather than copied. Relocation applies `opPostMove`, so
// self-referential values stay valid, and the scratch value's lifetime ends at its final
// relocation.
#[Swag.Inline]
func swap!{T}(x, y: *T)
    where never locks
    where x keeps y
    where y keeps x
    where drops T
{
    var tmp = #relocate deref x
    deref x = #relocate deref y
    deref y = #relocate tmp
}

// Swaps the values that `x` and `y` point to when `x` is greater, so that `x` holds the smaller one.
#[Swag.Inline]
func orderMinMax!{T}(x, y: *T)
{
    if deref x > deref y
    {
        swap(x, y)
    }
}

// Swaps the values that `x` and `y` point to when `x` is smaller, so that `x` holds the greater one.
#[Swag.Inline]
func orderMaxMin!{T}(x, y: *T)
{
    if deref x < deref y
    {
        swap(x, y)
    }
}
