#global private
#global #[Swag.Safety(.Overflow, false)]

#[Swag.NoInline]
func sumAtLeast(values: [*] const u32, count: u64, threshold: u32, seed: u64)->u64
{
    var total = seed
    for index in count
    {
        let value = values[index]
        if value >= threshold
        {
            total += value
        }
    }

    return total
}

#test
{
    var values: [67] u32
    for ref value, index in values
    {
        let low = cast(u32, index * 97)
        deref value = index % 3 == 0 ? low : 0xFFFF_FFFF_u32 - low
    }

    const Thresholds = [0_u32, 0x8000_0000_u32, 0xFFFF_FFFF_u32]
    const Seed       = 0xFFFF_FFFF_FFFF_FFD0_u64
    for threshold in Thresholds
    {
        var expected = Seed
        for count in values.count + 1
        {
            Swag.require(sumAtLeast(ref values[0], count, threshold, Seed) == expected)
            if count < values.count and values[count] >= threshold
            {
                expected += values[count]
            }
        }
    }
}
