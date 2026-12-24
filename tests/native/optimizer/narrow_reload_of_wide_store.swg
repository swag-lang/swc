#global private

// A small struct returned in one register, or copied out of a table by one wide move, is
// stored whole and then read back field by field. Each narrower read takes its bytes from
// the stored register, shifted down to the field, instead of waiting for the store.

struct Pair
{
    code:  u32
    count: u32
}

struct Range
{
    lo: u8
    hi: u8
}

struct Quad
{
    a: u8
    b: u8
    c: u16
    d: u32
}

const Ranges: [4] Range = [Range{0x80, 0xBF}, Range{0xA0, 0xBF}, Range{0x80, 0x9F}, Range{0x90, 0xBF}]

#[Swag.NoInline]
func makePair(seed: u32)->Pair
{
    return Pair{seed * 3 + 1, seed ^ 0xFFFF_0000}
}

#[Swag.NoInline]
func makeQuad(seed: u32)->Quad
{
    return Quad{cast #wrap (u8, seed), cast #wrap (u8, seed >> 8), cast #wrap (u16, seed >> 3), seed ^ 0x8000_0001}
}

#[Swag.Optimize(true), Swag.NoInline]
func pairSum(count: u32)->u64
{
    var total = 0_u64
    for i in count
    {
        let pair = makePair(i)
        total += cast(u64, pair.code) + (cast(u64, pair.count) << 20)
    }

    return total
}

#[Swag.Optimize(true), Swag.NoInline]
func quadSum(count: u32)->u64
{
    var total = 0_u64
    for i in count
    {
        let quad = makeQuad(i * 0x01010101)
        total += cast(u64, quad.a) + (cast(u64, quad.b) << 8) + (cast(u64, quad.c) << 16) + (cast(u64, quad.d) << 24)
    }

    return total
}

#[Swag.Optimize(true), Swag.NoInline]
func inRange(index: u32, value: u8)->bool
{
    let range = Ranges[index & 3]
    return range.lo <= value and value <= range.hi
}

#test
{
    var expectedPairs = 0_u64
    var expectedQuads = 0_u64
    for i in 100_u32
    {
        expectedPairs += cast(u64, i * 3 + 1) + (cast(u64, i ^ 0xFFFF_0000) << 20)
        let seed = i * 0x01010101
        expectedQuads += cast(u64, seed & 0xFF) + (cast(u64, (seed >> 8) & 0xFF) << 8) + (cast(u64, (seed >> 3) & 0xFFFF) << 16) + (cast(u64, seed ^ 0x8000_0001) << 24)
    }

    Swag.require(pairSum(100) == expectedPairs)
    Swag.require(quadSum(100) == expectedQuads)

    Swag.require(inRange(0, 0x80) and inRange(0, 0xBF) and not inRange(0, 0x7F) and not inRange(0, 0xC0))
    Swag.require(inRange(1, 0xA0) and not inRange(1, 0x9F) and inRange(1, 0xBF))
    Swag.require(inRange(2, 0x9F) and not inRange(2, 0xA0) and inRange(2, 0x80))
    Swag.require(inRange(3, 0x90) and not inRange(3, 0x8F) and not inRange(3, 0xC0))
}
