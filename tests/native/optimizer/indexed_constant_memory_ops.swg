#global private
using Swag

// A counted loop is unrolled to fixed offsets. The indexed memory operations
// may already have absorbed their load/store pairs before the index folds.
#[Swag.Optimize(true), Swag.NoInline]
func xorWords(values: [*] u32, mask: u32)
{
    for i in 16
    {
        values[i] ^= mask
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func incrementWords(values: [*] u32)
{
    for i in 16
    {
        values[i] += 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func decrementWords(values: [*] u32)
{
    for i in 16
    {
        values[i] -= 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func xorAt(values: [*] u32, index: u64, mask: u32)
{
    values[index] ^= mask
}

#test
{
    var values: [18] u32
    for i in 18
    {
        values[i] = cast(u32, i)
    }
    xorWords(ref values[1], 0x35)
    incrementWords(ref values[1])
    decrementWords(ref values[1])
    xorAt(ref values[0], 17, 0x72)
    Swag.require(values[0] == 0)
    for i in 1 until 17
    {
        Swag.require(values[i] == (cast(u32, i) ^ 0x35))
    }
    Swag.require(values[17] == (17 ^ 0x72))
}
