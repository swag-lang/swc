#global #[Swag.StrictSafety]
#global internal

// Computes one number from the bits that the mathematical functions of the runtime give.
//
// A test calls it, and also gives this source to the compiler: both must agree on every bit.
#[Swag.NoInline]
func mathBits()->u64
{
    // The special values, then any bits, then numbers of an ordinary size.
    const Specials: [12] u64 = [0, 0x8000_0000_0000_0000, 0x3FF0_0000_0000_0000, 0xBFF0_0000_0000_0000,
                                0x7FF0_0000_0000_0000, 0xFFF0_0000_0000_0000, 0x7FF8_0000_0000_0000, 1,
                                0x0010_0000_0000_0000, 0x7FEF_FFFF_FFFF_FFFF, 0x4008_0000_0000_0000, 0xC008_0000_0000_0000]
    const Prime = 0x0000_0100_0000_01B3_u64

    var seed   = 0x9E37_79B9_7F4A_7C15_u64
    var result = 0xCBF2_9CE4_8422_2325_u64
    for i in 4000_u32
    {
        seed ^= seed << 13
        seed ^= seed >> 7
        seed ^= seed << 17
        let size = 0x3F6_u64 + ((seed >> 52) & 15)
        let bits = i < 12 ? Specials[i] : i & 1 == 0 ? seed : (seed & 0x800F_FFFF_FFFF_FFFF) | size << 52
        let x    = cast #bit (f64, bits)
        let y    = cast #bit (f64, Specials[i % 12])
        for value in [Swag.cbrt(x), Swag.hypot(x, y), Swag.expm1(x), Swag.log1p(x), Swag.asinh(x), Swag.acosh(x), Swag.atanh(x)]
        {
            let part = value != value ? 7_u64 : cast #bit (u64, value)
            result = (result ^ part) * #wrap Prime
        }

        let short = cast #bit (f32, cast(u32, i & 1 == 0 ? seed & 0xFFFF_FFFF : (seed & 0x807F_FFFF) | (size - 0x380) << 23))
        let other = cast #bit (f32, cast(u32, (Specials[i % 12] >> 32) & 0xFFFF_FFFF))
        for value in [Swag.cbrt(short), Swag.hypot(short, other), Swag.expm1(short), Swag.log1p(short), Swag.asinh(short), Swag.acosh(short), Swag.atanh(short)]
        {
            let part = value != value ? 7_u64 : cast(u64, cast #bit (u32, value))
            result = (result ^ part) * #wrap Prime
        }
    }

    return result
}
