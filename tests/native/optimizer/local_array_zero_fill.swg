#global private

// A zero-initialized local array whose elements are read before they are all
// written. The backend splits that fill so the elements can live in registers,
// so every element must still start at zero - including the ones the code never
// assigns. Each case is checked against the same computation written with
// plain scalars, which takes a different path through the backend.

#[Swag.NoInline]
func mixArray(seed: u32)->u32
{
    var acc: [4] u32
    acc[0] = seed

    for _ in 8
    {
        acc[0] += acc[1]
        acc[1] ^= acc[2]
        acc[2] += acc[3]
        acc[3] ^= acc[0]
    }

    return acc[0] ^ acc[1] ^ acc[2] ^ acc[3]
}

#[Swag.NoInline]
func mixScalars(seed: u32)->u32
{
    var a0 = seed
    var a1 = 0_u32
    var a2 = 0_u32
    var a3 = 0_u32

    for _ in 8
    {
        a0 += a1
        a1 ^= a2
        a2 += a3
        a3 ^= a0
    }

    return a0 ^ a1 ^ a2 ^ a3
}

#[Swag.NoInline]
func untouchedTail(seed: u64)->u64
{
    var acc: [4] u64
    acc[1] = seed
    return acc[0] + acc[1] + acc[2] + acc[3]
}

#[Swag.NoInline]
func oneWriteThenSum(index: u64, value: u32)->u32
{
    var acc: [8] u32
    acc[index] = value
    var total = 0_u32
    for i in 8
    {
        total += acc[i]
    }
    return total
}

#test
{
    for i in 16_u32
    {
        Swag.require(mixArray(i) == mixScalars(i))
    }

    Swag.require(untouchedTail(0) == 0)
    Swag.require(untouchedTail(12_345) == 12_345)

    Swag.require(oneWriteThenSum(0, 5) == 5)
    Swag.require(oneWriteThenSum(7, 5) == 5)
    Swag.require(oneWriteThenSum(3, 0) == 0)
}
