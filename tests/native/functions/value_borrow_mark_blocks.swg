#global private
#global #[Swag.Safety(.ValueBorrow, true)]

struct Item { bytes: [16] u8 }

#[Swag.NoInline]
func writeWhileHeld(value: Item, target: [*] u8, count: u64)->u8
{
    Swag.memset(target, 9, count)
    return value.bytes[0]
}

// A write ending before the held value is allowed, but extending it by one byte must fail before writing.
// Exercise a single block, a block crossing, and the same cases around a page boundary.
#test
{
    const Page = 64 * 1024_u64
    var storage: [3 * Page] u8
    let boundary = (cast(u64, ref storage[0]) + 2 * Page) & ~(Page - 1)
    for offset in [128_u64, 144, 176, 191, Page - 16, Page - 1]
    {
        let held = cast(*Item, boundary - Page + offset)
        let before = cast([*] u8, held) - 1
        before[0] = 7
        held.bytes[0] = 0
        Swag.require(writeWhileHeld(deref held, before, 1) == 0 and before[0] == 9)
        let caught = Swag.catchPanic(func|held, before|() { discard writeWhileHeld(deref held, before, 2) })
        Swag.require(caught.raised and before[0] == 9 and held.bytes[0] == 0)
        held.bytes[0] = 17
        Swag.require(held.bytes[0] == 17)
    }
}
