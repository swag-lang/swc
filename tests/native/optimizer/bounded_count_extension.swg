#global private

// A count of bits is at most the width it counts, so its widening to an index or to a wider
// accumulator is already in the register and needs no zero extension of its own.

#[Swag.Optimize(true), Swag.NoInline]
func countHistogram(values: [..] const u8, buckets: [..] u32)
{
    for v in values
    {
        buckets[cast(u64, Swag.countOnes(v))] += 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func wideCounts(values: [..] const u32)->u64
{
    var total = 0_u64
    for v in values
    {
        total += cast(u64, Swag.countOnes(cast #wrap (u16, v)))
        total += cast(u64, Swag.leadingZeros(v | 1)) << 8
        total += cast(u64, Swag.trailingZeros(v | 0x8000_0000)) << 16
    }

    return total
}

#test
{
    var bytes: [256] u8
    for i in 256
    {
        bytes[i] = cast(u8, i)
    }

    var buckets: [9] u32
    countHistogram(bytes, buckets)
    let binomial = [1_u32, 8, 28, 56, 70, 56, 28, 8, 1]
    for i in 9
    {
        Swag.require(buckets[i] == binomial[i])
    }

    let values   = [0xFFFF_0001_u32, 0x0000_FFFF, 0x0001_0000, 0x8000_0000, 0x1234_5678]
    var expected = 0_u64
    expected += 1 + (0 << 8) + (0 << 16)
    expected += 16 + (16 << 8) + (0 << 16)
    expected += 0 + (15 << 8) + (16 << 16)
    expected += 0 + (0 << 8) + (31 << 16)
    expected += 8 + (3 << 8) + (3 << 16)
    Swag.require(wideCounts(values) == expected)
}
