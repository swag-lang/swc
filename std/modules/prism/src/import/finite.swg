#global internal

using Core, Core.Math

private const ExponentMask = 0x7F800000_u32     // Set in full in infinities and NaN only.

// Reports whether every value is finite.
func areFinite(values: [..] const f32)->bool
{
    let exponent = Simd.splatWide(ExponentMask)
    let first    = cast([*] const u32, values.buffer)
    let blocks   = values.count & ~7_u64
    var bad      = Simd.splatWide(0_u32)
    var index    = 0_u64
    while index < blocks
    {
        bad   |= cast #bit(Simd.U32x8, (Simd.loadWide(first + index) & exponent) == exponent)
        index += 8
    }

    var isBad = Simd.bitmask(bad) != 0
    for value in values[blocks until]
    {
        isBad = isBad or not Math.isFinite(value)
    }

    return not isBad
}

// Replaces the values that are not finite with zero.
func zeroNotFinite(values: [..] f32)
{
    let exponent = Simd.splatWide(ExponentMask)
    let first    = cast([*] u32, values.buffer)
    let blocks   = values.count & ~7_u64
    var index    = 0_u64
    while index < blocks
    {
        let bits = Simd.loadWide(first + index)
        let bad  = cast #bit(Simd.U32x8, (bits & exponent) == exponent)
        Simd.store(first + index, bits & ~bad)
        index += 8
    }

    for ref value in values[blocks until]
    {
        deref value = Math.isFinite(deref value) ? deref value : 0
    }
}
