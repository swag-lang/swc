#global private
using Swag

#[Swag.Optimize(true), Swag.NoInline]
func updateCopiedLanes(seed: u32, count, rounds: u64)->u64
{
    var initial: [4] u32 = [seed, seed + 3, seed + 7, seed + 11]
    var result = 0_u64
    for _ in count
    {
        var state = initial
        for _ in rounds
        {
            for lane in 4
            {
                state[lane] = (state[lane] + 17) ^ 0x10203
            }
        }
        result  += cast(u64, state[1]) + state[3]
        initial = state
    }
    return result
}

#[Swag.Optimize(true), Swag.NoInline]
func updateCopiedWideLanes(seed: u64, count, rounds: u64)->u64
{
    var initial: [2] u64 = [seed, seed + 0x100000003]
    var result = 0_u64
    for _ in count
    {
        var state = initial
        for _ in rounds
        {
            for lane in 2
            {
                state[lane] = (state[lane] + 17) ^ 0x10203
            }
        }
        result  += state[1]
        initial = state
    }
    return result
}

#test
{
    for count in [0_u64, 1, 3, 16]
    {
        var a            = 42_u32 + 3
        var b            = 42_u32 + 11
        var wide         = 42_u64 + 0x100000003
        var expected     = 0_u64
        var expectedWide = 0_u64
        for _ in count
        {
            for _ in 10
            {
                a    = (a + 17) ^ 0x10203
                b    = (b + 17) ^ 0x10203
                wide = (wide + 17) ^ 0x10203
            }
            expected     += cast(u64, a) + b
            expectedWide += wide
        }
        Swag.require(updateCopiedLanes(42, count, 10) == expected)
        Swag.require(updateCopiedWideLanes(42, count, 10) == expectedWide)
    }
}
