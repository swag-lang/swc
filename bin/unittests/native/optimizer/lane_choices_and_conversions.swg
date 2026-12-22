#global private
using Swag

// Loops that choose, count, convert or sum on lanes. Each one is compared with the same loop kept
// scalar, on every length up to a few packs past the widest one, and on the values where the
// lanes could differ from the scalar instructions: extremes, equal operands, both signs, not-a-number
// and both zeros.

const Longest = 75

#[Swag.Optimize(true), Swag.NoInline]
func countBelow(values: [..] const s32, limit: s32)->u64
{
    var n = 0_u64
    for i in values.count
    {
        if values[i] < limit
        {
            n += 1
        }
    }

    return n
}

#[Swag.Optimize(true), Swag.NoInline]
func countAtLeast(values: [..] const u32, limit: u32)->u32
{
    var n = 0_u32
    for v in values
    {
        if v >= limit
        {
            n += 1
        }
    }

    return n
}

#[Swag.Optimize(true), Swag.NoInline]
func countDifferent(values: [..] const s64, wanted: s64)->u64
{
    var n = 0_u64
    for v in values
    {
        if v != wanted
        {
            n += 1
        }
    }

    return n
}

#[Swag.Optimize(true), Swag.NoInline]
func countBytes(values: [..] const u8, wanted: u8)->u64
{
    var n = 0_u64
    for v in values
    {
        if v == wanted
        {
            n += 1
        }
    }

    return n
}

#[Swag.Optimize(true), Swag.NoInline]
func countBytesAbove(values: [..] const u8, limit: u8)->u32
{
    var n = 0_u32
    for v in values
    {
        if v > limit
        {
            n += 1
        }
    }

    return n
}

#[Swag.Optimize(true), Swag.NoInline]
func sumBytes(values: [..] const u8)->u32
{
    var sum = 0_u32
    for v in values
    {
        sum += v
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func sumBytesWide(values: [..] const u8)->u64
{
    var sum = 0_u64
    for v in values
    {
        sum += v
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func absolute(target: [..] s32, values: [..] const s32)
{
    for i in target.count
    {
        target[i] = values[i] < 0 ? -values[i] : values[i]
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func atLeast(target: [..] s32, values: [..] const s32, floor: s32)
{
    for i in target.count
    {
        target[i] = values[i] < floor ? floor : values[i]
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func pick(target: [..] s32, values: [..] const s32, others: [..] const s32, limit: s32)
{
    for i in target.count
    {
        target[i] = values[i] > limit ? values[i] : others[i]
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func pickEqual(target: [..] s32, values: [..] const s32, others: [..] const s32, wanted: s32)
{
    for i in target.count
    {
        target[i] = values[i] == wanted ? others[i] : values[i]
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func mark(target: [..] s32, values: [..] const s32, limit, below, above: s32)
{
    for i in target.count
    {
        target[i] = values[i] < limit ? below : above
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func markEqual(target: [..] u32, values: [..] const u32, wanted, same: u32)
{
    for i in target.count
    {
        target[i] = values[i] == wanted ? same : values[i]
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func floorBytes(target: [..] u8, values: [..] const u8, floor: u8)
{
    for i in target.count
    {
        target[i] = values[i] < floor ? floor : values[i]
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func pickBytes(target: [..] u8, values, others: [..] const u8, limit: u8)
{
    for i in target.count
    {
        target[i] = values[i] >= limit ? others[i] : values[i]
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func clampUp(target: [..] f32, values: [..] const f32, factor: f32)
{
    for i in target.count
    {
        target[i] = Swag.min(values[i] * factor, 1)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func clampDown(target: [..] f32, values: [..] const f32, factor: f32)
{
    for i in target.count
    {
        target[i] = Swag.max(values[i] * factor, 0)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func roots(target: [..] f32, values: [..] const f32)
{
    for i in target.count
    {
        target[i] = Swag.sqrt(values[i])
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func rootsWide(target: [..] f64, values: [..] const f64)
{
    for i in target.count
    {
        target[i] = Swag.sqrt(values[i])
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func toFloat(target: [..] f32, values: [..] const s32)
{
    for i in target.count
    {
        target[i] = cast(f32, values[i])
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func toInteger(target: [..] s32, values: [..] const f32)
{
    for i in target.count
    {
        target[i] = cast(s32, values[i])
    }
}

// The same loops, one element at a time.
#[Swag.Optimize(false), Swag.NoInline]
func check(ints, others: [..] const s32, words: [..] const u32, longs: [..] const s64, bytes, otherBytes: [..] const u8, floats: [..] const f32, doubles: [..] const f64)
{
    let count = ints.count
    var target:       [Longest] s32
    var wordTarget:   [Longest] u32
    var byteTarget:   [Longest] u8
    var floatTarget:  [Longest] f32
    var doubleTarget: [Longest] f64

    for limit in [-2147483648, -1, 0, 5, 2147483647]
    {
        var below = 0_u64
        for v in ints
        {
            below += v < limit ? 1 : 0
        }

        Swag.require(countBelow(ints, limit) == below)

        atLeast(target[0 until count], ints, limit)
        for i in count
        {
            Swag.require(target[i] == (ints[i] < limit ? limit : ints[i]))
        }

        mark(target[0 until count], ints, limit, 17, -3)
        for i in count
        {
            Swag.require(target[i] == (ints[i] < limit ? 17 : -3))
        }

        pick(target[0 until count], ints, others, limit)
        for i in count
        {
            Swag.require(target[i] == (ints[i] > limit ? ints[i] : others[i]))
        }

        pickEqual(target[0 until count], ints, others, limit)
        for i in count
        {
            Swag.require(target[i] == (ints[i] == limit ? others[i] : ints[i]))
        }
    }

    for limit in [0_u32, 1, 0x7FFFFFFF, 0x80000000, 0xFFFFFFFF]
    {
        var atLeastCount = 0_u32
        for v in words
        {
            atLeastCount += v >= limit ? 1 : 0
        }

        Swag.require(countAtLeast(words, limit) == atLeastCount)

        markEqual(wordTarget[0 until count], words, limit, 99)
        for i in count
        {
            Swag.require(wordTarget[i] == (words[i] == limit ? 99_u32 : words[i]))
        }
    }

    for wanted in [0_s64, 0x100000000, -1]
    {
        var different = 0_u64
        for v in longs
        {
            different += v != wanted ? 1 : 0
        }

        Swag.require(countDifferent(longs, wanted) == different)
    }

    for limit in [0_u8, 1, 127, 128, 255]
    {
        var equal = 0_u64
        var above = 0_u32
        for v in bytes
        {
            equal += v == limit ? 1 : 0
            above += v > limit ? 1 : 0
        }

        Swag.require(countBytes(bytes, limit) == equal)
        Swag.require(countBytesAbove(bytes, limit) == above)

        floorBytes(byteTarget[0 until count], bytes, limit)
        for i in count
        {
            Swag.require(byteTarget[i] == (bytes[i] < limit ? limit : bytes[i]))
        }

        pickBytes(byteTarget[0 until count], bytes, otherBytes, limit)
        for i in count
        {
            Swag.require(byteTarget[i] == (bytes[i] >= limit ? otherBytes[i] : bytes[i]))
        }
    }

    var sum = 0_u64
    for v in bytes
    {
        sum += v
    }

    Swag.require(sumBytes(bytes) == sum)
    Swag.require(sumBytesWide(bytes) == sum)

    toFloat(floatTarget[0 until count], ints)
    for i in count
    {
        Swag.require(floatTarget[i] == cast(f32, ints[i]))
    }

    clampUp(floatTarget[0 until count], floats, 0.5)
    for i in count
    {
        Swag.require(sameBits(floatTarget[i], Swag.min(floats[i] * 0.5, 1)))
    }

    clampDown(floatTarget[0 until count], floats, 0.5)
    for i in count
    {
        Swag.require(sameBits(floatTarget[i], Swag.max(floats[i] * 0.5, 0)))
    }

    rootsWide(doubleTarget[0 until count], doubles)
    for i in count
    {
        Swag.require(doubleTarget[i] == Swag.sqrt(doubles[i]))
    }

    // Roots, conversions and opposites stay in the range the language defines.
    var small:       [Longest] s32
    var smallFloats: [Longest] f32
    for i in count
    {
        small[i]       = ints[i] / 2
        smallFloats[i] = cast(f32, ints[i] % 100000) * 0.37
    }

    var positive: [Longest] f32
    for i in count
    {
        positive[i] = Swag.abs(smallFloats[i])
    }

    roots(floatTarget[0 until count], positive[0 until count])
    for i in count
    {
        Swag.require(sameBits(floatTarget[i], Swag.sqrt(positive[i])))
    }

    absolute(target[0 until count], small[0 until count])
    for i in count
    {
        Swag.require(target[i] == (small[i] < 0 ? -small[i] : small[i]))
    }

    toInteger(target[0 until count], smallFloats[0 until count])
    for i in count
    {
        Swag.require(target[i] == cast(s32, smallFloats[i]))
    }
}

// Equal bits, or two values that are not numbers.
func sameBits(a, b: f32)->bool
{
    return cast #bit (u32, a) == cast #bit (u32, b) or (a != a and b != b)
}

#test
{
    var ints, others:      [Longest] s32
    var words:             [Longest] u32
    var longs:             [Longest] s64
    var bytes, otherBytes: [Longest] u8
    var floats:            [Longest] f32
    var doubles:           [Longest] f64

    let intEdges   = [0_s32, -1, 5, 2147483647, -2147483648, 4, 6]
    let wordEdges  = [0_u32, 1, 0x7FFFFFFF, 0x80000000, 0xFFFFFFFF, 0x80000001]
    let longEdges  = [0_s64, 0x100000000, -1, 1, 0x100000001]
    let byteEdges  = [0_u8, 1, 127, 128, 255, 129, 126, 254, 2]
    let floatEdges = [0_u32, 0x80000000, 0x7FC00000, 0x7F800000, 0xFF800000, 0x3F800000, 0x40000000, 0x40400000, 0xC0000000, 1]
    for i in Longest
    {
        ints[i]       = intEdges[i % intEdges.count] ^ cast(s32, i / 7 * 3)
        others[i]     = cast(s32, i) * 1000003 - 77
        words[i]      = wordEdges[(i * 5) % wordEdges.count]
        longs[i]      = longEdges[(i * 3) % longEdges.count]
        bytes[i]      = byteEdges[(i * 7) % byteEdges.count]
        otherBytes[i] = cast(u8, (i * 37) & 0xFF)
        floats[i]     = cast #bit (f32, floatEdges[(i * 3) % floatEdges.count])
        doubles[i]    = cast(f64, i) * 1.75
    }

    for count in Longest + 1
    {
        check(ints[0 until count], others[0 until count], words[0 until count], longs[0 until count], bytes[0 until count], otherBytes[0 until count], floats[0 until count], doubles[0 until count])
    }
}
