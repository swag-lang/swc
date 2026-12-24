#[Swag.NoInline]
func castUnsignedToDouble(value: u64)->f64 => cast(f64, value)

#test
{
    let values: [15] u64 = [
        0, 1, 0xFFFFFFFF, 0x100000000,
        0x1FFFFFFFFFFFFF, 0x20000000000000, 0x20000000000001,
        0x20000000000003, 0x20000000000005,
        0x7FFFFFFFFFFFFFFF, 0x8000000000000000,
        0x8000000000000001, 0xFFFFFFFFFFFFF7FF,
        0xFFFFFFFFFFFFFC00, 0xFFFFFFFFFFFFFFFF
        ]
    let bits: [15] u64 = [
        0, 0x3FF0000000000000, 0x41EFFFFFFFE00000, 0x41F0000000000000,
        0x433FFFFFFFFFFFFF, 0x4340000000000000, 0x4340000000000000,
        0x4340000000000002, 0x4340000000000002,
        0x43E0000000000000, 0x43E0000000000000,
        0x43E0000000000000, 0x43EFFFFFFFFFFFFF,
        0x43F0000000000000, 0x43F0000000000000
        ]

    for i in values.count
    {
        Swag.require(cast #bit (u64, castUnsignedToDouble(values[i])) == bits[i])
    }
}

#[Swag.NoInline]
func castShiftedToFloat(value: u32)->f32 => cast(f32, (value >> 8))

#[Swag.NoInline]
func castHighClearedToFloat(value: u64)->f32 => cast(f32, (value >> 1))

#[Swag.NoInline]
func castMaskedToDouble(value: u64)->f64 => cast(f64, (value & 0x7FFF_FFFF_FFFF_FFFF))

#[Swag.NoInline]
func castVariableShiftToDouble(value, count: u64)->f64 => cast(f64, (value >> count))

#test
{
    Swag.require(castShiftedToFloat(Swag.U32.Max) == 16_777_215)
    Swag.require(castMaskedToDouble(Swag.U64.Max) == 0x8000_0000_0000_0000)
    Swag.require(castVariableShiftToDouble(Swag.U64.Max, 0) == 18_446_744_073_709_551_616.0)

    // The shifted integer is one above an f32 midpoint. The intermediate f64 rounds to the tie.
    let aboveMidpoint = 0x8000_0080_0000_0002_u64
    Swag.require(cast #bit (u32, castHighClearedToFloat(aboveMidpoint)) == 0x5E80_0000)
}
