#global #[Swag.StrictSafety]
#global private

using Swag

struct Point
{
    x, y: s32
}

enum Level: u8
{
    Low
    High
}

struct Shown
{
    #[Swag.View]
    value: maybe *const u64
}

struct Mixed
{
    points: [2] Point
    letter: rune
    level:  Level
}

// A copy of bytes hides who owns a value and what it shows, so only numbers pass.
#assert(Slice.isPlainValue(u8))
#assert(Slice.isPlainValue(Mixed))
#assert(Slice.canBeZero(Mixed))
#assert(not Slice.isPlainValue(String))
#assert(not Slice.isPlainValue(Own!{Point}))
#assert(not Slice.isPlainValue(Shown))
#assert(not Slice.isPlainValue(string))
#assert(not Slice.isPlainValue(any))
#assert(not Slice.isPlainValue(#type [..] u8))
#assert(not Slice.isPlainValue(#type func()))

#test
{
    let from: [4] u32 = [1, 2, 3, 4]
    var into: [6] u32
    Slice.copy(into[1 until 5], from)
    Swag.require(Slice.equals(into, [0_u32, 1, 2, 3, 4, 0]))

    // Nothing is copied from an empty slice.
    Slice.copy(into[0 until 0], from[2 until 2])
    Swag.require(Slice.equals(into, [0_u32, 1, 2, 3, 4, 0]))

    // The two parts share storage, in both directions.
    Slice.copyOverlapping(into[2 until 6], into[1 until 5])
    Swag.require(Slice.equals(into, [0_u32, 1, 1, 2, 3, 4]))
    Slice.copyOverlapping(into[0 until 4], into[2 until 6])
    Swag.require(Slice.equals(into, [1_u32, 2, 3, 4, 3, 4]))
}

#test
{
    var points: [3] Point
    Slice.fill(points, {1, 2})
    Swag.require(points[0].x == 1 and points[2].y == 2)
    Slice.clear(points[1 until 3])
    Swag.require(points[0].y == 2 and points[1].x == 0 and points[2].y == 0)

    var bytes: [40] u8
    Slice.fill(bytes[1 until 39], 7)
    Swag.require(bytes[0] == 0 and bytes[1] == 7 and bytes[38] == 7 and bytes[39] == 0)

    var levels: [3] Level
    Slice.fill(levels, .High)
    Swag.require(levels[2] == .High)

    var numbers: Array!{f64}
    numbers.resize(5)
    Slice.fill(numbers.toSlice(), 0.5)
    Swag.require(numbers[4] == 0.5)
    Slice.clear(numbers.toSlice())
    Swag.require(numbers[4] == 0)
}

// Two slices with other counts stop the program, and the target keeps what it had.
#test
{
    let from: [4] u8 = [1, 2, 3, 4]
    var into: [3] u8
    let isShort      = Swag.catchPanic(func|ref into, from|() { Slice.copy(into, from) })
    let isLong       = Swag.catchPanic(func|ref into, from|() { Slice.copyOverlapping(into, from[0 until 2]) })
    Swag.require(isShort.raised and isLong.raised)
    Swag.require(Slice.equals(into, [0_u8, 0, 0]))
}
