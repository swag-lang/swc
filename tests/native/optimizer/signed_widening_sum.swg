#global private
#global #[Swag.Safety(.Overflow, false)]

using Swag

#[Swag.NoInline]
func sumS32IntoS64(values: [*] const s32, count: u64, seed: s64)->s64
{
    var total = seed
    for i in count
    {
        total += cast(s64, values[i])
    }

    return total
}

#[Swag.NoInline]
func addWidened(total: s64, value: s32)->s64 => total + cast(s64, value)

#test
{
    let spread = [S32.Min, S32.Max, -1_s32, 0_s32, 1_s32, -40_s32, 73_s32]
    let seeds  = [S64.Min, -3_s64, 0_s64, 3_s64, S64.Max]
    var values: [101] s32
    for i in values.count
    {
        values[i] = spread[i % spread.count]
    }

    for count in 97_u64
    {
        for offset in 5_u64
        {
            for seed in seeds
            {
                var total = seed
                for i in count
                {
                    total = addWidened(total, values[i + offset])
                }

                Swag.require(sumS32IntoS64(values.buffer + offset, count, seed) == total)
            }
        }
    }
}
