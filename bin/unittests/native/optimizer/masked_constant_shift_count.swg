#global private

// A masked shift count drops its mask, because the processor masks the count
// itself, and then folds to an immediate once its value is known. That
// immediate can exceed the 0x7F limit of the encoding: the count must keep
// its low bits there, not saturate. 0x484 is a shift by 4, not by 31.

#[Swag.NoInline]
func left32(seed: u64)->u32
{
    let wide: s16 = (cast #wrap (s16, seed) & 0) + #wrap 1156
    return 57_u32 << (cast #wrap (u32, wide) & 31)
}

#[Swag.NoInline]
func right32(seed: u64)->u32
{
    let wide: s16 = (cast #wrap (s16, seed) & 0) + #wrap 1156
    return 0x80000000_u32 >> (cast #wrap (u32, wide) & 31)
}

#[Swag.NoInline]
func left64(seed: u64)->u64
{
    let wide: s16 = (cast #wrap (s16, seed) & 0) + #wrap 200
    return 57_u64 << (cast #wrap (u64, wide) & 63)
}

#[Swag.NoInline]
func right64(seed: u64)->u64
{
    let wide: s16 = (cast #wrap (s16, seed) & 0) + #wrap 1156
    return 0x8000000000000000_u64 >> (cast #wrap (u64, wide) & 63)
}

#[Swag.NoInline]
func arithmetic64(seed: u64)->s64
{
    let wide: s16 = (cast #wrap (s16, seed) & 0) + #wrap 192
    return -4096_s64 >> (cast #wrap (u64, wide) & 63)
}

#test
{
    for seed in [0_u64, 1, 0xFFFF, 0x123456789]
    {
        Swag.require(left32(seed) == 912)
        Swag.require(right32(seed) == 0x08000000)
        Swag.require(left64(seed) == 57 << 8)
        Swag.require(right64(seed) == 0x0800000000000000)
        Swag.require(arithmetic64(seed) == -4096)
    }
}
