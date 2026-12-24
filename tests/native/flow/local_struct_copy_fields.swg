#global private

// A local copy of a struct that a loop updates field by field is copied in and out whole.
// Each field must still reach the destination, including the one the loop never touches.
struct Engine
{
    low:   u64
    range: u32
    tag:   u32
}

struct Wide
{
    first:  u64
    second: u16
    third:  u8
    fourth: u8
    fifth:  u32
}

#[Swag.NoInline]
func advance(source: *Engine, count: u32)
{
    var local = deref source
    for i in count
    {
        local.low   = local.low * 3 + cast(u64, i)
        local.range = local.range ^ cast(u32, local.low >> 7)
    }

    deref source = local
}

#[Swag.NoInline]
func advanceWide(source: *Wide, count: u32)
{
    var local = deref source
    for i in count
    {
        local.first  += cast(u64, local.third) + cast(u64, i)
        local.second += 3
        local.fifth  ^= local.fifth << 1 | 1
    }

    deref source = local
}

#test
{
    var engine = Engine{0x1234, 7, 0xCAFE}
    advance(ref engine, 10)

    var low   = 0x1234_u64
    var range = 7_u32
    for i in 10_u32
    {
        low   = low * 3 + cast(u64, i)
        range = range ^ cast(u32, low >> 7)
    }

    Swag.require(engine.low == low)
    Swag.require(engine.range == range)
    Swag.require(engine.tag == 0xCAFE)

    var wide = Wide{100, 2, 5, 9, 0x10}
    advanceWide(ref wide, 6)
    Swag.require(wide.third == 5)
    Swag.require(wide.fourth == 9)
    Swag.require(wide.second == 2 + 18)

    var first = 100_u64
    var fifth = 0x10_u32
    for i in 6_u32
    {
        first += 5 + cast(u64, i)
        fifth ^= fifth << 1 | 1
    }

    Swag.require(wide.first == first)
    Swag.require(wide.fifth == fifth)
}
