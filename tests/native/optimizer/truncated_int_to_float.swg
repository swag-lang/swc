#global private

// A u32 converts to f32 through the signed 64-bit conversion, `cvtsi2ss xmm, r64`,
// whose width operand names the 32-bit float it writes. Read as a 32-bit reader,
// the conversion let the dword copy that truncates the u64 widen to a qword
// copy, and then disappear: the upper half of the u64 reached the conversion.

#[Swag.NoInline]
func truncatedToFloat(start: f32, wide: u64)->f32
{
    return start + cast(f32, cast #wrap (u32, wide))
}

#[Swag.NoInline]
func truncatedToDouble(wide: u64)->f64
{
    return cast(f64, cast #wrap (u32, wide)) * 0.5
}

#test
{
    Swag.require(truncatedToFloat(0.0, 0x9E3779B9_0000_0010) == 16.0)
    Swag.require(truncatedToFloat(1.0, 0xFFFF_FFFF_0000_0003) == 4.0)
    Swag.require(truncatedToDouble(0x8000_0000_0000_0020) == 16.0)
}
