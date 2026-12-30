#global #[Swag.StrictSafety, Swag.NeverLocks]

// George Marsaglia's multiply-with-carry generator.
#global namespace Random
#global public

// George Marsaglia's 32-bit multiply-with-carry generator.
#[Swag.Opaque]
struct MultiplyWithCarry32
{
    internal
    {
        w: u32 = 521288629
        z: u32 = 362436069
    }
}

impl MultiplyWithCarry32
{
    private const MultiplierW = 18000_u32
    private const MultiplierZ = 36969_u32

    // Returns `value`, or `fallback` when a component could no longer change after it.
    //
    // A step of `multiplier` keeps zero, and the largest value that it can reach, as they are.
    private func usableSeed(value, multiplier, fallback: u32)->u32
    {
        let next = multiplier * (value & 0xFFFF) + (value >> 16)
        return next == 0 or next == (multiplier << 16) - 1 ? fallback : value
    }

    // Seeds both components from one 32-bit value.
    //
    // A few values, zero included, would leave a component without change: the default one replaces them.
    mtd seedU32(value: u32)
    {
        .seedU32(value, 0)
    }

    // Seeds the two state components independently.
    //
    // The default value of a component replaces one that would leave it without change, such as zero.
    mtd seedU32(value1, value2: u32)
    {
        .w = usableSeed(value1, MultiplierW, fallback: 521288629)
        .z = usableSeed(value2, MultiplierZ, fallback: 362436069)
    }

    // Returns the next pseudorandom 32-bit value.
    #[Swag.Safety(.Overflow, false)]
    mtd nextU32()->u32
    {
        .z = MultiplierZ * (.z & 0xFFFF) + (.z >> 16)
        .w = MultiplierW * (.w & 0xFFFF) + (.w >> 16)
        return (.z << 16) + .w
    }
}
