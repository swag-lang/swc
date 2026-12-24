#global private

// The second `lhs != rhs` materializes its boolean after an integer zero, `b & 0`,
// cleared with `xor`. Folding booleans whose compare is decided took that `xor`
// for the flags the `setne` reads, skipping the compare right above it: ZF set,
// `setne` became 0, and the select took the wrong arm.

#[Swag.NoInline]
func select(a: u64, b: u64)->u64
{
    let lhs    = -8191.75
    let rhs    = cast(f64, cast #wrap (s16, a)) * -0.125
    let first  = (lhs != rhs) ? cast(f32, b) : 7.0_f32
    let zero   = cast(f64, b & 0)
    let second = (lhs != rhs) ? 1000.0_f32 : first
    return cast(u64, zero) ^ cast(u64, cast #bit (u32, second))
}

#test
{
    Swag.require(select(16948416010138329614, 3) == 0x447A0000)
    Swag.require(select(0, 3) == 0x447A0000)
}
