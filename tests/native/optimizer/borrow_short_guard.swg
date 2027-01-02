#global private
#global #[Swag.Safety(.ValueBorrow, true)]

struct Held { bytes: [96] u8 }

#[Swag.NoInline]
func clear65(value: Held, target: [*] u8)->u8
{
    Swag.memset(target, 7, 65)
    return value.bytes[0]
}

#[Swag.NoInline]
func clear66(value: Held, target: [*] u8)->u8
{
    Swag.memset(target, 9, 66)
    return value.bytes[0]
}

#[Swag.NoInline]
func clearDynamic(value: Held, target: [*] u8, count: u64)->u8
{
    Swag.memset(target, 11, count)
    return value.bytes[0]
}

// A successful write may end at the borrow. A write crossing it must stop before any byte changes.
#test
{
    var storage: [320] u8
    let boundary = (cast(u64, ref storage[0]) + 128) & ~63_u64
    let held = cast(*Held, boundary)
    held.bytes[0] = 17
    let before = cast([*] u8, boundary - 66)

    Swag.require(clear65(deref held, before + 1) == 17 and before[1] == 7 and before[65] == 7)
    before[1] = 3
    let short = Swag.catchPanic(func|held, before|() { discard clear65(deref held, before + 2) })
    Swag.require(short.raised and before[2] == 7 and held.bytes[0] == 17)

    Swag.require(clear66(deref held, before) == 17 and before[0] == 9 and before[65] == 9)
    let wide = Swag.catchPanic(func|held, before|() { discard clear66(deref held, before + 1) })
    Swag.require(wide.raised and before[1] == 9 and held.bytes[0] == 17)

    Swag.require(clearDynamic(deref held, cast([*] u8, held), 0) == 17)
    let dynamic = Swag.catchPanic(func|held, before|() { discard clearDynamic(deref held, before + 1, 66) })
    Swag.require(dynamic.raised and before[1] == 9 and held.bytes[0] == 17)
}

#[Swag.NoInline]
func writeLoop(value: Held, target: [..] u8)->u8
{
    for i in target.count
    {
        target[i] = 23
    }
    return value.bytes[0]
}

// A moved question over 65 bytes must preserve both the end boundary and the first conflicting write.
#test
{
    var storage: [384] u8
    let boundary = (cast(u64, ref storage[0]) + 128) & ~63_u64
    let start = cast([*] u8, boundary)
    let held  = cast(*Held, boundary + 128)
    held.bytes[0] = 17
    for count in [128_u64, 129, 192]
    {
        start[0] = 0
        start[127] = 0
        let range = Swag.makeSlice(start, count)
        let caught = Swag.catchPanic(func|held, range|() { discard writeLoop(deref held, range) })
        Swag.require(caught.raised == (count > 128) and start[0] == 23 and start[127] == 23 and held.bytes[0] == 17)
    }
}
