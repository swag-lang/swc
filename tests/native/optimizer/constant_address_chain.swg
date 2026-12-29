#global private

// A fully unrolled mask chain used to advance one constant per optimizer sweep.
// Keep the conditional count so this exercises the original core bit-test shape.
#[Swag.Optimize(true), Swag.NoInline]
func countBits16(value: u16)->u16
{
    let input = cast(u32, value)
    var count = 0_u16
    var mask  = 1_u32
    for _ in 16
    {
        if input & mask
        {
            count += 1
        }
        mask <<= 1
    }
    return count
}

#[Swag.Optimize(false), Swag.NoInline]
func countBitsReference(value: u16)->u16
{
    var input = value
    var count = 0_u16
    while input
    {
        count += input & 1
        input >>= 1
    }
    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func countWrapping32(value: u32)->u32
{
    var mask  = 0x80000000_u32
    var count = 0_u32
    for _ in 16
    {
        if value & mask
        {
            count += 1
        }
        mask <<= 1
    }
    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func countWrapping64(value: u64)->u64
{
    var mask  = 0x8000000000000000_u64
    var count = 0_u64
    for _ in 16
    {
        if value & mask
        {
            count += 1
        }
        mask <<= 1
    }
    return count
}

#test
{
    for value in 65536
    {
        Swag.require(countBits16(cast(u16, value)) == countBitsReference(cast(u16, value)))
    }
    Swag.require(countWrapping32(0xFFFFFFFF) == 1)
    Swag.require(countWrapping32(0x7FFFFFFF) == 0)
    Swag.require(countWrapping64(0xFFFFFFFFFFFFFFFF) == 1)
    Swag.require(countWrapping64(0x7FFFFFFFFFFFFFFF) == 0)
}
