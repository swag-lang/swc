#global private

// A memory intrinsic whose size is a compile-time constant is materialized by the compiler
// instead of calling the runtime, so the two forms are two implementations of one contract and
// must answer identically. Regression: 'Swag.memcmp' loaded its bytes sign-extended on the
// materialized path and zero-extended in the runtime, so a differing byte of 0x80 or above made
// the two disagree about which sequence was greater.

#[Swag.NoInline]
func compareDynamic(left, right: [*] const void, size: u64)->s32
{
    return Swag.memcmp(left, right, size)
}

#[Swag.NoInline]
func fillDynamic(target: [*] void, value: u8, size: u64)
{
    Swag.memset(target, value, size)
}

// The sizes below straddle every block width the materialized forms use: the vector block, the
// machine word, and each smaller tail step.
#[Swag.NoInline]
func compareStatic1(left, right: [*] const u8)->s32 => Swag.memcmp(left, right, 1)
#[Swag.NoInline]
func compareStatic7(left, right: [*] const u8)->s32 => Swag.memcmp(left, right, 7)
#[Swag.NoInline]
func compareStatic16(left, right: [*] const u8)->s32 => Swag.memcmp(left, right, 16)
#[Swag.NoInline]
func compareStatic17(left, right: [*] const u8)->s32 => Swag.memcmp(left, right, 17)
#[Swag.NoInline]
func compareStatic64(left, right: [*] const u8)->s32 => Swag.memcmp(left, right, 64)

#[Swag.NoInline]
func fillStatic8(target: [*] u8, value: u8) { Swag.memset(target, value, 8) }
#[Swag.NoInline]
func fillStatic64(target: [*] u8, value: u8) { Swag.memset(target, value, 64) }
#[Swag.NoInline]
func fillStatic67(target: [*] u8, value: u8) { Swag.memset(target, value, 67) }

// A byte at or above 0x80 orders above a smaller one: 'Swag.memcmp' reads bytes, not signed chars.
#test
{
    var high: [64] u8
    var low:  [64] u8

    for index in 64
    {
        high[index] = 0x20
        low[index]  = 0x20
    }

    high[3] = 0xFF
    low[3]  = 0x01
    Swag.require(compareStatic64(ref high[0], ref low[0]) > 0)
    Swag.require(compareStatic64(ref low[0], ref high[0]) < 0)
    Swag.require(compareStatic64(ref high[0], ref low[0]) == compareDynamic(ref high[0], ref low[0], 64))
    Swag.require(compareStatic64(ref low[0], ref high[0]) == compareDynamic(ref low[0], ref high[0], 64))
}

// The materialized answer matches the runtime one for a difference at every position, whatever
// block width covers it.
#test
{
    var left:  [64] u8
    var right: [64] u8
    for index in 64
    {
        left[index]  = cast(u8, ((index * 7 + 3) & 0xFF))
        right[index] = left[index]
    }

    for position in 64
    {
        let saved = right[position]
        right[position] = saved ^ 0x80_u8

        Swag.require(compareStatic64(ref left[0], ref right[0]) == compareDynamic(ref left[0], ref right[0], 64))
        if position < 17
        {
            Swag.require(compareStatic17(ref left[0], ref right[0]) == compareDynamic(ref left[0], ref right[0], 17))
        }
        if position < 16
        {
            Swag.require(compareStatic16(ref left[0], ref right[0]) == compareDynamic(ref left[0], ref right[0], 16))
        }
        if position < 7
        {
            Swag.require(compareStatic7(ref left[0], ref right[0]) == compareDynamic(ref left[0], ref right[0], 7))
        }
        if position < 1
        {
            Swag.require(compareStatic1(ref left[0], ref right[0]) == compareDynamic(ref left[0], ref right[0], 1))
        }

        right[position] = saved
    }

    Swag.require(compareStatic64(ref left[0], ref right[0]) == 0)
    Swag.require(compareStatic17(ref left[0], ref right[0]) == 0)
    Swag.require(compareStatic16(ref left[0], ref right[0]) == 0)
    Swag.require(compareStatic7(ref left[0], ref right[0]) == 0)
    Swag.require(compareStatic1(ref left[0], ref right[0]) == 0)
}

// A non-zero fill writes the same bytes whether the compiler materializes it or the runtime does,
// at sizes below and above the width where the fill widens to a vector register.
#test
{
    var materialized: [80] u8
    var called:       [80] u8

    fillStatic8(ref materialized[0], 0xA5)
    fillDynamic(ref called[0], 0xA5, 8)
    Swag.require(materialized == called)

    fillStatic64(ref materialized[0], 0x5A)
    fillDynamic(ref called[0], 0x5A, 64)
    Swag.require(materialized == called)

    fillStatic67(ref materialized[0], 0xC3)
    fillDynamic(ref called[0], 0xC3, 67)
    Swag.require(materialized == called)
}
