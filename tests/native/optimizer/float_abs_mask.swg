#global private
#global #[Swag.Safety(.NaN, false)]

#[Swag.NoInline]
func abs32(bits: u32)->u32 => cast #bit(u32, Swag.abs(cast #bit(f32, bits)))

#[Swag.NoInline]
func abs64(bits: u64)->u64 => cast #bit(u64, Swag.abs(cast #bit(f64, bits)))

#test
{
    for bits in [0_u32, 1, 0x007F_FFFF, 0x0080_0000, 0x3F80_0000, 0x7F80_0000, 0x7F80_0001,
                 0x7FC1_2345, 0x8000_0000, 0x8000_0001, 0xFF80_0000, 0xFF80_0001, Swag.U32.Max]
    {
        Swag.require(abs32(bits) == bits & 0x7FFF_FFFF)
    }

    for bits in [0_u64, 1, 0x000F_FFFF_FFFF_FFFF, 0x0010_0000_0000_0000, 0x3FF0_0000_0000_0000,
                 0x7FF0_0000_0000_0000, 0x7FF0_0000_0000_0001, 0x7FF8_0000_0000_1234,
                 0x8000_0000_0000_0000, 0x8000_0000_0000_0001, 0xFFF0_0000_0000_0001, Swag.U64.Max]
    {
        Swag.require(abs64(bits) == bits & 0x7FFF_FFFF_FFFF_FFFF)
    }
}
