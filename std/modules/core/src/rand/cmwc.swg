#global namespace Random
#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

// George Marsaglia's CMWC (Complementary Multiply With Carry) 4096 random number generator.
#[Swag.Opaque]
struct ComplementaryMultiplyWithCarry4096
{
    internal
    {
        state: [4096] u32
        carry: u32
        index: u32 = 4096
    }
}

impl ComplementaryMultiplyWithCarry4096
{
    // Seeds the generator with a 32-bit value.
    mtd seedU32(value: u32)
    {
        var generator: MultiplyWithCarry32
        generator.seedU32(value)
        for stateIndex in (.state).count
        {
            .state[stateIndex] = generator.nextU32()
        }

        .index = 4095
        .carry = value % 809430660
    }

    // Returns the next pseudorandom 32-bit value.
    //
    // A generator that was never seeded seeds itself with a fixed value first.
    #[Swag.Safety(.Overflow, false)]
    mtd nextU32()->u32
    {
        const a = 18782_u64
        const r = 0xFFFFFFFE

        // An index past the state means the generator was never seeded.
        if .index > 4095
        {
            .seedU32(362436)
        }

        .index = (.index + 1) & 4095
        let t = a * cast(u64, .state[.index]) + cast(u64, .carry)
        .carry = cast(u32, (t >> 32))
        var x = cast(u32, t) + .carry
        if x < .carry
        {
            x      += 1
            .carry += 1
        }

        let v = cast(u32, (r - x))
        .state[.index] = v
        return v
    }
}
