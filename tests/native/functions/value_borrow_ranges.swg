#global private
#global #[Swag.Safety(.ValueBorrow, true)]

struct Small { bytes: [96] u8 }
struct Large { bytes: [2048] u8 }

#[Swag.NoInline]
func mutateSmall(value: Small, target: *Small, index: u64)->u8
{
    target.bytes[index] = 17
    return value.bytes[index]
}

#[Swag.NoInline]
func mutateLarge(value: Large, target: *Large, index: u64)->u8
{
    target.bytes[index] = 23
    return value.bytes[index]
}

// Both ends and internal boundaries remain protected regardless of stack alignment.
#test
{
    var value: Small
    for index in [0_u64, 63, 64, 95]
    {
        let caught = Swag.catchPanic(func|ref value, index|() { discard mutateSmall(value, ref value, index) })
        Swag.require(caught.raised and value.bytes[index] == 0)
    }
    var other: Small
    Swag.require(mutateSmall(value, ref other, 95) == 0 and other.bytes[95] == 17)
    value.bytes[95] = 19
    Swag.require(value.bytes[95] == 19)
}

// Ranges too wide for the small-range filter must still check every overlapping write.
#test
{
    var value: Large
    for index in [0_u64, 511, 512, 2047]
    {
        let caught = Swag.catchPanic(func|ref value, index|() { discard mutateLarge(value, ref value, index) })
        Swag.require(caught.raised and value.bytes[index] == 0)
    }
    var other: Large
    Swag.require(mutateLarge(value, ref other, 2047) == 0 and other.bytes[2047] == 23)
    value.bytes[2047] = 29
    Swag.require(value.bytes[2047] == 29)
}

#[Swag.NoInline]
func readInner(value: Small)->u8 => value.bytes[0]

#[Swag.NoInline]
func removeInner(value: Small, target: *Small)->u8
{
    Swag.assert(readInner(value) == value.bytes[0])
    target.bytes[0] = 31
    return value.bytes[0]
}

// Removing an overlapping inner borrow must retain the outer borrow's filter entries.
#test
{
    var value: Small
    let caught = Swag.catchPanic(func|ref value|() { discard removeInner(value, ref value) })
    Swag.require(caught.raised and value.bytes[0] == 0)
}

// A 64 KiB boundary can fall inside either operand of the overlap check.
#test
{
    const RegionSize = 64 * 1024_u64
    var storage: [3 * RegionSize] u8
    let boundary = (cast(u64, ref storage[0]) + 2 * RegionSize) & ~(RegionSize - 1)
    let crossing = cast(*Small, boundary - 48)

    for index in [0_u64, 95]
    {
        let caught = Swag.catchPanic(func|crossing, index|() { discard mutateSmall(deref crossing, crossing, index) })
        Swag.require(caught.raised and crossing.bytes[index] == 0)
        crossing.bytes[index] = 29
        Swag.require(crossing.bytes[index] == 29)
    }

    #[Swag.NoInline]
    func clearSmall(value: Small, target: *Small)->u8
    {
        deref target = {}
        return value.bytes[0]
    }

    let before = cast(*Small, boundary - 96)
    let after  = cast(*Small, boundary)
    for value in [before, after]
    {
        let caught = Swag.catchPanic(func|value, crossing|() { discard clearSmall(deref value, crossing) })
        Swag.require(caught.raised and crossing.bytes[0] == 29 and crossing.bytes[95] == 29)
    }
}

// A short write can reach a borrow from the previous block. A larger one can start two blocks away.
#test
{
    #[Swag.NoInline]
    func clear(value: Small, target: [*] u8, size: u64)->u8
    {
        Swag.memset(target, 7, size)
        return value.bytes[0]
    }

    var storage: [320] u8
    let boundary = (cast(u64, ref storage[0]) + 128) & ~63_u64
    let held     = cast(*Small, boundary)
    for distance in [63_u64, 65, 96, 127, 128]
    {
        let start  = cast([*] u8, boundary - distance)
        let result = clear(deref held, start, distance)
        Swag.require(result == 0 and start[distance - 1] == 7)
        let caught = Swag.catchPanic(func|held, start, distance|() { discard clear(deref held, start, distance + 1) })
        Swag.require(caught.raised and held.bytes[0] == 0)
    }
}

// Two blocks fit the short-write filter when aligned. Shifting that write
// by one byte must still detect the overlap with a third block.
#test
{
    #[Swag.NoInline]
    func clear(value: Small, target: [*] u8)->u8
    {
        Swag.memset(target, 0, 128)
        return value.bytes[0]
    }

    var storage: [320] u8
    let boundary = (cast(u64, ref storage[0]) + 128) & ~63_u64
    let start    = cast([*] u8, boundary - 128)
    for offset in [127_u64, 128]
    {
        let held = cast(*Small, start + offset)
        held.bytes[0] = 17
        if offset == 128
        {
            start[127] = 7
            Swag.require(clear(deref held, start) == 17 and start[127] == 0)
        }

        let target = start + (offset - 127)
        let caught = Swag.catchPanic(func|held, target|() { discard clear(deref held, target) })
        Swag.require(caught.raised and held.bytes[0] == 17)
    }
}

// A fixed-size store can reach the first byte held in the next block.
#test
{
    struct Block { bytes: [64] u8 }

    #[Swag.NoInline]
    func store(value: Small, target: *Block)->u8
    {
        deref target = {}
        return value.bytes[0]
    }

    var storage: [320] u8
    let boundary = (cast(u64, ref storage[0]) + 128) & ~63_u64
    let held     = cast(*Small, boundary)
    held.bytes[0] = 17
    let before = cast(*Block, boundary - 64)
    before.bytes[63] = 7
    Swag.require(store(deref held, before) == 17 and before.bytes[63] == 0)
    let crossing = cast(*Block, boundary - 63)
    let caught   = Swag.catchPanic(func|held, crossing|() { discard store(deref held, crossing) })
    Swag.require(caught.raised and held.bytes[0] == 17)
}

// A fixed nonzero fill or move can reach the last byte of the next block.
// An overlapping move may read the held bytes but may not write any of them.
#test
{
    #[Swag.NoInline]
    func change(value: Small, target: [*] u8, fill: bool)->u8
    {
        if fill
        {
            Swag.memset(target, 7, 96)
        }
        else
        {
            Swag.memmove(target, target + 1, 96)
        }

        return value.bytes[0]
    }

    var storage: [320] u8
    let boundary = (cast(u64, ref storage[0]) + 128) & ~63_u64
    let start    = cast([*] u8, boundary)
    let held     = cast(*Small, boundary + 96)
    held.bytes[0] = 17
    for fill in [true, false]
    {
        Swag.require(change(deref held, start, fill) == 17 and start[95] == (fill ? 7 : 17))
        let caught = Swag.catchPanic(func|held, start, fill|() { discard change(deref held, start + 1, fill) })
        Swag.require(caught.raised and held.bytes[0] == 17)
    }
}

// Fixed byte intrinsics check the entire range, including the first byte after the short-write limit.
#test
{
    #[Swag.NoInline]
    func clear(value: Small, target: [*] u8)->u8
    {
        Swag.memset(target, 0, 66)
        return value.bytes[0]
    }

    #[Swag.NoInline]
    func copy(value: Small, target: [*] u8)->u8
    {
        var source: [64] u8
        Swag.memcpy(target, ref source[0], 64)
        return value.bytes[0]
    }

    var storage: [320] u8
    let boundary = (cast(u64, ref storage[0]) + 128) & ~63_u64
    let held     = cast(*Small, boundary)
    held.bytes[0] = 17
    let before = cast([*] u8, boundary - 66)
    before[65] = 7
    Swag.require(clear(deref held, before) == 17 and before[65] == 0)
    before[65] = 9
    Swag.require(copy(deref held, before + 2) == 17 and before[65] == 0)
    let wide  = Swag.catchPanic(func|held, before|() { discard clear(deref held, before + 1) })
    let short = Swag.catchPanic(func|held, before|() { discard copy(deref held, before + 3) })
    Swag.require(wide.raised and short.raised and held.bytes[0] == 17)
}

// Fixed copies and clears stay inside the local array, including its last field.
#test
{
    var source: Small
    source.bytes[0]  = 37
    source.bytes[95] = 43
    var rows: [2] Small
    Swag.memcpy(ref rows[1], ref source, #sizeof(Small))
    Swag.memset(ref rows[0], 0, #sizeof(Small))
    Swag.require(rows[1].bytes[0] == 37 and rows[1].bytes[95] == 43)
}

#[Swag.Inline]
func clearArgument(target: *Small)->u8
{
    Swag.memset(target, 0, #sizeof(Small))
    return 1
}

#[Swag.NoInline]
func readArgument(value: Small, extra: u8)->u8 => value.bytes[0] + extra

// Even a fixed, in-bounds clear must not overwrite an earlier argument.
#test
{
    let caught = Swag.catchPanic(func() {
        var local: Small
        local.bytes[0] = 47
        discard readArgument(local, clearArgument(ref local))
    })
    Swag.require(caught.raised)
}
