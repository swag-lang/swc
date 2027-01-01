#global private
#global #[Swag.Safety(.ValueBorrow | .BoundCheck | .Overflow, true)]

// A loop can ask once whether what it writes is free, and test the ends of a number instead of each turn. When the answer
// is no, the turn that must stop has to stop by itself, once the ones before it are done. Each case moves the held value,
// or the size of the array, over all the turns and past both ends.

const Count = 40

struct Item { first, second: u64 }

#[Swag.NoInline]
func up(cells: [..] Item, start, end: u64)
{
    var i = start
    while i < end
    {
        cells[i].second = i + 1
        i += 1
    }
}

#[Swag.NoInline]
func upByThree(cells: [..] Item, start, end: u64)
{
    var i = start
    while i < end
    {
        cells[i].second = i + 1
        i += 3
    }
}

#[Swag.NoInline]
func upToLast(cells: [..] Item, start, end: u64)
{
    let last = end - 1
    var i    = start
    while i <= last
    {
        cells[i].second = i + 1
        i += 1
    }
}

#[Swag.NoInline]
func untilSame(cells: [*] Item, start, end: u64)
{
    var i = start
    while i != end
    {
        cells[i].second = i + 1
        i += 1
    }
}

#[Swag.NoInline]
func down(cells: [..] Item, start, end: u64)
{
    var i = end
    while i > start
    {
        i -= 1
        cells[i].second = i + 1
    }
}

#[Swag.NoInline]
func downByTwo(cells: [..] Item, start, end: u64)
{
    var i = cast(s64, end) - 1
    while i >= cast(s64, start)
    {
        cells[cast(u64, i)].second = cast(u64, i) + 1
        i -= 2
    }
}

#[Swag.NoInline]
func mirrored(cells: [..] Item, start, end: u64)
{
    for i in start until end
    {
        cells[start + end - 1 - i].second = start + end - i
    }
}

#[Swag.NoInline]
func short(cells: [..] Item, start, end: u32)
{
    for i in start until end
    {
        cells[i].second = cast(u64, i) + 1
    }
}

#[Swag.NoInline]
func signed(cells: [*] Item, start, end: s32)
{
    var i = start
    while i < end
    {
        cells[i].second = cast(u64, i) + 1
        i += 1
    }
}

// The write comes before the test of the counter, and the first turn always runs.
#[Swag.NoInline]
func testedLast(cells: [..] Item, start, end: u64)
{
    var i = start
    for
    {
        cells[i].second = i + 1
        i += 1
        if i >= end
        {
            break
        }
    }
}

// It comes before the counter is known to be under the last one: the counter goes farther.
#[Swag.NoInline]
func goesPast(cells: [..] Item, start, end: u64)
{
    let last = end - 1
    var i    = start
    for
    {
        cells[i].second = i + 1
        if i >= last
        {
            break
        }

        i += 3
    }
}

#[Swag.NoInline]
func leavesEarly(cells: [..] Item, start, end: u64)
{
    for i in start until end
    {
        if cells[i].first == 1
        {
            break
        }

        cells[i].second = i + 1
    }
}

enum Shape
{
    Up
    UpByThree
    UpToLast
    UntilSame
    Down
    DownByTwo
    Mirrored
    Short
    Signed
    TestedLast
    GoesPast
    LeavesEarly
}

#[Swag.NoInline]
func run(shape: Shape, cells: [..] Item, start, end: u64)
{
    switch shape
    {
    case .Up:          up(cells, start, end)
    case .UpByThree:   upByThree(cells, start, end)
    case .UpToLast:    upToLast(cells, start, end)
    case .UntilSame:   untilSame(cells.buffer, start, end)
    case .Down:        down(cells, start, end)
    case .DownByTwo:   downByTwo(cells, start, end)
    case .Mirrored:    mirrored(cells, start, end)
    case .Short:       short(cells, cast(u32, start), cast(u32, end))
    case .Signed:      signed(cells.buffer, cast(s32, start), cast(s32, end))
    case .TestedLast:  testedLast(cells, start, end)
    case .GoesPast:    goesPast(cells, start, end)
    case .LeavesEarly: leavesEarly(cells, start, end)
    }
}

// Tells which cells a shape writes, in order. It stops before `held`, or before the end of the array.
func predict(shape: Shape, cells: [..] Item, start, end, held, size: u64)->bool
{
    var turns = end > start ? end - start : 0_u64
    var step  = 1_u64
    switch shape
    {
    case .UpByThree:  step = 3
    case .DownByTwo:  step = 2
    case .TestedLast: turns = turns == 0 ? 1_u64 : turns
    case .GoesPast:
        turns = turns == 0 ? 1_u64 : turns + 2
        step  = 3
    default: break
    }

    let isBack = shape == .Down or shape == .DownByTwo or shape == .Mirrored
    var turn   = 0_u64
    while turn < turns
    {
        let at = isBack ? end - 1 - turn : start + turn
        if at >= size
        {
            return true
        }

        if shape == .LeavesEarly and cells[at].first == 1
        {
            return false
        }

        if at == held
        {
            return true
        }

        cells[at].second = at + 1
        turn += step
    }

    return false
}

#[Swag.NoInline]
func hold(value: Item, shape: Shape, cells: [..] Item, start, end: u64)->u64
{
    run(shape, cells, start, end)
    return value.first + value.second
}

func compare(shape: Shape, start, end, held, size: u64, last: bool)
{
    var cells, wanted: [Count] Item
    if last
    {
        cells[end - 2].first  = 1
        wanted[end - 2].first = 1
    }

    let stops  = predict(shape, wanted, start, end, held, size)
    let caught = Swag.catchPanic(func|ref cells, shape, start, end, held, size|() {
        discard hold(cells[held], shape, cells[0 until size], start, end)
    })
    Swag.require(caught.raised == stops)
    for i in Count
    {
        Swag.require(cells[i].first == wanted[i].first and cells[i].second == wanted[i].second)
    }
}

#test
{
    for shape in Shape
    {
        // The unchecked pointers have no size.
        let isSliced = shape != .UntilSame and shape != .Signed
        for ends in [[3_u64, 30], [0_u64, 9], [5_u64, 6], [7_u64, 7]]
        {
            for held in Count
            {
                compare(shape, ends[0], ends[1], held, Count, false)
            }

            // The array ends before the last turn, with and without a held value on the way.
            for size in ends[0] until ends[1] + 1 where isSliced
            {
                compare(shape, ends[0], ends[1], Count - 1, size, false)
                compare(shape, ends[0], ends[1], ends[0] + (ends[1] - ends[0]) / 2, size, false)
            }
        }

        if shape == .LeavesEarly
        {
            for held in Count
            {
                compare(shape, 3, 30, held, Count, true)
            }
        }
    }
}

// So many turns that the size of what they can write is not a number of 64 bits.
#[Swag.NoInline]
func untilMark(cells: [*] Item, end: u64)
{
    var i: u64
    while i < end
    {
        cells[i].second = i + 1
        if cells[i].first == 1
        {
            break
        }

        i += 1
    }
}

#[Swag.NoInline]
func holdMark(value: Item, cells: [*] Item, end: u64)->u64
{
    untilMark(cells, end)
    return value.first + value.second
}

#test
{
    for end in [12_u64, (1_u64 << 60) + 1, 1_u64 << 61, Swag.U64.Max]
    {
        for held in 20_u64
        {
            var cells: [20] Item
            cells[9].first = 1
            let caught = Swag.catchPanic(func|ref cells, held, end|() { discard holdMark(cells[held], ref cells[0], end) })
            Swag.require(caught.raised == (held <= 9))
            for i in 20_u64
            {
                Swag.require(cells[i].second == (i <= 9 and i < held ? i + 1 : 0_u64))
            }
        }
    }
}

// Four numbers of each group, whose positions grow by four.
#[Swag.NoInline]
func spread(pixels: [..] u8, values: [..] const u8)
{
    for i in values.count
    {
        pixels[4 * i]     = values[i]
        pixels[4 * i + 1] = values[i]
        pixels[4 * i + 2] = values[i]
        pixels[4 * i + 3] = 255
    }
}

struct Block { bytes: [20] u8 }

#[Swag.NoInline]
func holdBlock(value: Block, pixels: [..] u8, values: [..] const u8)->u8
{
    spread(pixels, values)
    return value.bytes[0]
}

#test
{
    var values: [24] u8
    for i in 24
    {
        values[i] = cast(u8, i + 1)
    }

    for count in [1_u64, 11, 24]
    {
        let last = count * 4
        for size in 100_u64
        {
            var pixels: [160] u8
            let caught = Swag.catchPanic(func|ref pixels, ref values, size, count|() { spread(pixels[0 until size], values[0 until count]) })
            Swag.require(caught.raised == (size < last))
            for i in 160_u64
            {
                let wanted = i >= size or i >= last ? 0_u8 : i % 4 == 3 ? 255_u8 : values[i / 4]
                Swag.require(pixels[i] == wanted)
            }
        }

        for first in 130_u64
        {
            var pixels: [160] u8
            let caught = Swag.catchPanic(func|ref pixels, ref values, first, count|() {
                discard holdBlock(deref cast(*Block, ref pixels[first]), pixels, values[0 until count])
            })
            Swag.require(caught.raised == (first < last))
            for i in 160_u64
            {
                let wanted = i >= first or i >= last ? 0_u8 : i % 4 == 3 ? 255_u8 : values[i / 4]
                Swag.require(pixels[i] == wanted)
            }
        }
    }
}

// The positions leave the numbers of 64 bits, or of the counter.
#[Swag.NoInline]
func farther(cells: [*] u8, first, count: u64)->u64
{
    var done: u64
    for i in count
    {
        cells[i] = cast(u8, (first + i) & 1)
        done     += 1
    }

    return done
}

// The position goes past the largest number and stays under `end`: the turns before are not the only ones that write.
#[Swag.NoInline]
func comesBack(cells: [*] u8, start, end: u64, turns: u64)
{
    var i    = start
    var done = turns
    while i < end
    {
        cells[i] = 1
        i        = i + #wrap 7
        done     -= 1
        if done == 0
        {
            break
        }
    }
}

#[Swag.NoInline]
func holdBack(value: Block, cells: [*] u8, turns: u64)->u8
{
    comesBack(cells, Swag.U64.Max - 9, Swag.U64.Max, turns)
    return value.bytes[0]
}

#[Swag.NoInline]
func climb(cells: [..] u32, start, end: u32, step: u32)
{
    var i = start
    while i < end
    {
        cells[i & 7] = 1
        i += step
    }
}

#[Swag.NoInline]
func climbFixed(cells: [..] u8, start, end: u32)
{
    var i = start
    while i < end
    {
        cells[cast(u64, i) - 4294967200] = 1
        i += 7
    }
}

#test
{
    // The number of turns before the sum is too large.
    for room in [6_u64, 9, 100]
    {
        for count in 12_u64
        {
            var cells: [16] u8
            let first  = Swag.U64.Max - room + 1
            let caught = Swag.catchPanic(func|ref cells, first, count|() { discard farther(ref cells[0], first, count) })
            Swag.require(caught.raised == (count > room))
            for i in 16_u64
            {
                Swag.require(cells[i] == (i < Swag.min(count, room) ? cast(u8, (first & 1) + (i & 1)) & 1 : 0_u8))
            }
        }
    }

    for held in 60_u64
    {
        var cells: [128] u8
        let caught = Swag.catchPanic(func|ref cells, held|() {
            discard holdBack(deref cast(*Block, ref cells[held]), cast([*] u8, ref cells[10]), 8)
        })

        // The writes go to 0, 7, 14 and so on until 49.
        Swag.require(caught.raised == (held <= 49))
        for i in 128_u64
        {
            Swag.require(cells[i] == (i % 7 == 0 and i <= 49 and i < held ? 1_u8 : 0_u8))
        }
    }

    var words: [8] u32
    let caught = Swag.catchPanic(func|ref words|() { climb(words, 4294967280, Swag.U32.Max, 7) })
    Swag.require(caught.raised and words[0] == 1 and words[7] == 1 and words[6] == 1)

    var bytes: [128] u8
    let other = Swag.catchPanic(func|ref bytes|() { climbFixed(bytes, 4294967200, Swag.U32.Max) })
    Swag.require(other.raised)
    for i in 128_u64
    {
        Swag.require(bytes[i] == (i < 96 and i % 7 == 0 ? 1_u8 : 0_u8))
    }
}
