#global private

// ---------------------------------------------------------------------------
// 'Swag.Proven' turns the named runtime checks on for one function and rejects
// it when a check of those classes is still in its generated code. The sound
// half below must stay silent in every build configuration; the fault half
// names the check no proof removed.
// ---------------------------------------------------------------------------

// The loop counter of a fixed array is in range by construction.
#[Swag.Proven(.BoundCheck)]
func provenLoopSum(values: [4] s32)->s32
{
    var total = 0
    for i in 4
    {
        total += values[i]
    }

    return total
}

// A bound the program tested itself decides the same test on the access.
#[Swag.Proven(.BoundCheck)]
func provenTestedRead(values: [..] const s32, index: u64)->s32
{
    if index >= values.count
    {
        return 0
    }

    return values[index]
}

// A class the attribute does not name keeps its ordinary guard.
#[Swag.Proven(.BoundCheck)]
func provenOtherClass(values: [4] s32, delta: s32)->s32 => values[0] + delta

#test
{
    let values = [1, 2, 3, 4]
    Swag.require(provenLoopSum(values) == 10)
    Swag.require(provenTestedRead(values, 2) == 3)
    Swag.require(provenTestedRead(values, 4) == 0)
    Swag.require(provenOtherClass(values, 5) == 6)
}

// Nothing bounds the index.
#[Swag.Proven(.BoundCheck)]
func unprovenRead(values: [..] const s32, index: u64)->s32
{
    return values[index]     // swc-expected-error {{sanity_err_unproven_guard}}
}

// The test bounds another value than the one that indexes.
#[Swag.Proven(.BoundCheck)]
func unprovenOtherIndex(values: [..] const s32, index: u64, other: u64)->s32
{
    if other >= values.count
    {
        return 0
    }

    return values[index]     // swc-expected-error {{sanity_err_unproven_guard}}
}

// A sum of two unknown values can overflow.
#[Swag.Proven(.Overflow)]
func unprovenAdd(left: s32, right: s32)->s32
{
    return left + right     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    let values = [1, 2, 3, 4]
    Swag.require(unprovenRead(values, 1) == 2)
}

#test
{
    let values = [1, 2, 3, 4]
    Swag.require(unprovenOtherIndex(values, 1, 0) == 2)
}

#test
{
    Swag.require(unprovenAdd(1, 2) == 3)
}

// A count the program tested decides every index below it, whether the test returns
// early, opens a chain of 'and', or is the first link of a chain of 'or'.
#[Swag.Proven(.BoundCheck)]
func provenCountedRead(values: [..] const u8)->u8
{
    if values.count < 4
    {
        return 0
    }

    return values[3]
}

#[Swag.Proven(.BoundCheck)]
func provenAndChain(values: [..] const u8)->bool
{
    return values.count >= 3 and values[0] == 0xEF and values[1] == 0xBB and values[2] == 0xBF
}

#[Swag.Proven(.BoundCheck)]
func provenOrChain(values: [..] const u8)->bool
{
    if values.count < 4 or values[0] != 0x1F or values[1] != 0x8B or values[2] != 8
    {
        return false
    }

    return true
}

#[Swag.Proven(.BoundCheck)]
func provenTextPrefix(text: string)->bool
{
    return text.count >= 2 and text[0] == '0'_u8 and (text[1] == 'x'_u8 or text[1] == 'X'_u8)
}

#test
{
    Swag.require(provenCountedRead([1_u8, 2, 3, 4]) == 4)
    Swag.require(provenCountedRead([1_u8, 2, 3]) == 0)
    Swag.require(provenAndChain([0xEF_u8, 0xBB, 0xBF]))
    Swag.require(not provenAndChain([0xEF_u8, 0xBB]))
    Swag.require(provenOrChain([0x1F_u8, 0x8B, 8, 0]))
    Swag.require(not provenOrChain([0x1F_u8, 0x8B, 8]))
    Swag.require(provenTextPrefix("0x10"))
    Swag.require(not provenTextPrefix("0"))
}

// The count tested is one short of the index read.
#[Swag.Proven(.BoundCheck)]
func unprovenCountedRead(values: [..] const u8)->u8
{
    if values.count < 3
    {
        return 0
    }

    return values[3]     // swc-expected-error {{sanity_err_unproven_guard}}
}

// The last link reads one past what the first link established.
#[Swag.Proven(.BoundCheck)]
func unprovenAndChain(values: [..] const u8)->bool
{
    return values.count >= 2 and values[0] == 1 and values[2] == 3     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    Swag.require(unprovenCountedRead([1_u8, 2, 3, 4]) == 4)
}

#test
{
    Swag.require(unprovenAndChain([1_u8, 2, 3]))
}

// The same test with the count written first.
#[Swag.Proven(.BoundCheck)]
func provenCountFirst(values: [..] const s32, index: u64)->s32
{
    if values.count <= index
    {
        return 0
    }

    return values[index]
}

#test
{
    let values = [1, 2, 3, 4]
    Swag.require(provenCountFirst(values, 3) == 4)
    Swag.require(provenCountFirst(values, 4) == 0)
}

// A count that may equal the index does not bound it.
#[Swag.Proven(.BoundCheck)]
func unprovenCountFirst(values: [..] const s32, index: u64)->s32
{
    if values.count < index
    {
        return 0
    }

    return values[index]     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    let values = [1, 2, 3, 4]
    Swag.require(unprovenCountFirst(values, 3) == 4)
}

// A count read from a local the frame holds is the same cell however its address was taken.
struct ProvenReader
{
    data: [..] const u8
}

impl ProvenReader
{
    #[Swag.NoInline]
    mtd const remaining()->[..] const u8 => .data

    #[Swag.Proven(.BoundCheck)]
    mtd const startsWithMark()->bool
    {
        let bytes = .remaining()
        return bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
    }
}

#test
{
    var reader: ProvenReader
    reader.data = [0xEF_u8, 0xBB, 0xBF, 1]
    Swag.require(reader.startsWithMark())
    reader.data = [0xEF_u8, 0xBB]
    Swag.require(not reader.startsWithMark())
}

// A slice to the end checks its end against the count it was given: the same value.
#[Swag.Proven(.BoundCheck)]
func provenSliceRest(values: [..] const u8, offset: u64)->u64
{
    if offset >= values.count
    {
        return 0
    }

    return values[offset to].count
}

// A subtraction guarded by a test of its two operands cannot wrap, whether the test returns
// early, compares with a constant, or is the first link of a chain of 'or'.
#[Swag.Proven(.Overflow)]
func provenDifference(a, b: u64)->u64
{
    if a < b
    {
        return 0
    }

    return a - b
}

#[Swag.Proven(.Overflow)]
func provenOffset(value: u32)->u32
{
    if value < 0x10000
    {
        return 0
    }

    return value - 0x10000
}

#[Swag.Proven(.Overflow)]
func provenRoom(count, extra, limit: u64)->bool
{
    return count > limit or extra > limit - count
}

#test
{
    Swag.require(provenSliceRest([1_u8, 2, 3], 1) == 2)
    Swag.require(provenSliceRest([1_u8, 2, 3], 3) == 0)
    Swag.require(provenDifference(5, 3) == 2)
    Swag.require(provenDifference(3, 5) == 0)
    Swag.require(provenOffset(0x10001) == 1)
    Swag.require(provenOffset(5) == 0)
    Swag.require(not provenRoom(1, 2, 4))
    Swag.require(provenRoom(1, 4, 4))
    Swag.require(provenRoom(5, 0, 4))
}

// The test is on another pair than the one subtracted.
#[Swag.Proven(.Overflow)]
func unprovenDifference(a, b, c: u64)->u64
{
    if a < c
    {
        return 0
    }

    return a - b     // swc-expected-error {{sanity_err_unproven_guard}}
}

// The test allows the subtraction to go one below zero.
#[Swag.Proven(.Overflow)]
func unprovenOffset(value: u32)->u32
{
    if value < 0xFFFF
    {
        return 0
    }

    return value - 0x10000     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    Swag.require(unprovenDifference(5, 3, 1) == 2)
}

#test
{
    Swag.require(unprovenOffset(0x10001) == 1)
}

// Two tests of one value bound it together, and an index offset from it, or widened from a
// narrower type, is read through it.
#[Swag.Proven(.BoundCheck | .Overflow)]
func provenOffsetIndex(value: u64)->u8
{
    const Table: [4] u8 = [1, 2, 3, 4]
    if value >= 0x80 and value <= 0x83
    {
        return Table[value - 0x80]
    }

    return 0
}

#[Swag.Proven(.BoundCheck | .Overflow)]
func provenNarrowIndex(value: u8)->u8
{
    const Table: [4] u8 = [1, 2, 3, 4]
    if value >= 0x80 and value <= 0x83
    {
        return Table[value - 0x80]
    }

    return 0
}

#test
{
    Swag.require(provenOffsetIndex(0x81) == 2)
    Swag.require(provenOffsetIndex(0x84) == 0)
    Swag.require(provenNarrowIndex(0x83) == 4)
    Swag.require(provenNarrowIndex(0x7F) == 0)
}

// The range admits one value past the table.
#[Swag.Proven(.BoundCheck)]
func unprovenOffsetIndex(value: u64)->u8
{
    const Table: [4] u8 = [1, 2, 3, 4]
    if value >= 0x80 and value <= 0x84
    {
        return Table[value - 0x80]     // swc-expected-error {{sanity_err_unproven_guard}}
    }

    return 0
}

#test
{
    Swag.require(unprovenOffsetIndex(0x81) == 2)
}

// A dword value tested below 0x80 fits a byte: the narrowing needs no check.
#[Swag.Proven(.Overflow)]
func provenNarrowCast(value: u32)->u8
{
    if value <= 0x7F
    {
        return cast(u8, value)
    }

    return 0
}

// The test admits 0x100, which does not fit a byte.
#[Swag.Proven(.Overflow)]
func unprovenNarrowCast(value: u32)->u8
{
    if value <= 0x100
    {
        return cast(u8, value)     // swc-expected-error {{sanity_err_unproven_guard}}
    }

    return 0
}

#test
{
    Swag.require(provenNarrowCast(0x41) == 0x41)
    Swag.require(provenNarrowCast(0x141) == 0)
    Swag.require(unprovenNarrowCast(0x41) == 0x41)
}

// The high nibble of a byte is below 16: the index needs no check.
#[Swag.Proven(.BoundCheck)]
func provenHighNibble(value: u8)->u8
{
    const Hex: [16] u8 = [48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 65, 66, 67, 68, 69, 70]
    return Hex[value >> 4]
}

// A byte shifted by three reaches 31, past the table.
#[Swag.Proven(.BoundCheck)]
func unprovenShiftIndex(value: u8)->u8
{
    const Hex: [16] u8 = [48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 65, 66, 67, 68, 69, 70]
    return Hex[value >> 3]     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    Swag.require(provenHighNibble(0xF0) == 70)
    Swag.require(provenHighNibble(0x0F) == 48)
    Swag.require(unprovenShiftIndex(0x40) == 56)
}

// Nothing exceeds the largest value: the room left below it cannot borrow.
#[Swag.Proven(.Overflow)]
func provenRoomBelowMax(value: u64)->u64
{
    return Swag.U64.Max - value
}

// A byte stays below 0x100: subtracting it from 0x100 cannot borrow.
#[Swag.Proven(.Overflow)]
func provenRoomAboveByte(value: u8)->u64
{
    return 0x100 - cast(u64, value)
}

// Any value above 1000 borrows.
#[Swag.Proven(.Overflow)]
func unprovenRoomBelowConstant(value: u64)->u64
{
    return 1000 - value     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    Swag.require(provenRoomBelowMax(1) == Swag.U64.Max - 1)
    Swag.require(provenRoomAboveByte(0xFF) == 1)
    Swag.require(unprovenRoomBelowConstant(10) == 990)
}

struct ProvenLimbs
{
    count: u32
}

// The count is tested against the table size before the loop: every turn's counter is
// below it, so the index needs no check.
#[Swag.Proven(.BoundCheck)]
func provenLoopBelowCount(values: [64] u64, limbs: *ProvenLimbs)->u64
{
    let count = cast(u64, limbs.count)
    if count > 64
    {
        return 0
    }

    var total: u64 = 0
    for index in count
    {
        total ^= values[index]
    }

    return total
}

// The test admits a count of 65, one turn past the table.
#[Swag.Proven(.BoundCheck)]
func unprovenLoopPastCount(values: [64] u64, limbs: *ProvenLimbs)->u64
{
    let count = cast(u64, limbs.count)
    if count > 65
    {
        return 0
    }

    var total: u64 = 0
    for index in count
    {
        total ^= values[index]     // swc-expected-error {{sanity_err_unproven_guard}}
    }

    return total
}

// Without a test of the count, nothing bounds the counter.
#[Swag.Proven(.BoundCheck)]
func unprovenLoopUntestedCount(values: [64] u64, limbs: *ProvenLimbs)->u64
{
    var total: u64 = 0
    for index in cast(u64, limbs.count)
    {
        total ^= values[index]     // swc-expected-error {{sanity_err_unproven_guard}}
    }

    return total
}

#test
{
    var values: [64] u64
    values[2] = 5
    var limbs: ProvenLimbs
    limbs.count = 3
    Swag.require(provenLoopBelowCount(values, ref limbs) == 5)
    Swag.require(unprovenLoopPastCount(values, ref limbs) == 5)
    Swag.require(unprovenLoopUntestedCount(values, ref limbs) == 5)
    limbs.count = 70
    Swag.require(provenLoopBelowCount(values, ref limbs) == 0)
}

// 'Swag.Proven' after a 'Swag.Safety' that turns its class off turns it back on, so the
// operation still needs a proof.
#[Swag.Safety(.BoundCheck, false), Swag.Proven(.BoundCheck)]
func unprovenAfterSafetyOff(values: [..] const s32, index: u64)->s32
{
    return values[index]     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    let values = [1, 2, 3, 4]
    Swag.require(unprovenAfterSafetyOff(values, 1) == 2)
}

// The smaller of a value and a constant is at most that constant: each way into the join
// brings its bound, the constant on one and the test that chose the value on the other.
#[Swag.Proven(.Overflow)]
func provenMinNarrow(size: u64)->u32
{
    return cast(u32, Swag.min(size, 4096_u64))
}

// A clamp joins its 'min' into its 'max', and keeps the upper bound of the first.
#[Swag.Proven(.Overflow)]
func provenClampNarrow(size: u64)->u32
{
    return cast(u32, Swag.max(Swag.min(size, 262144_u64), 256_u64))
}

// A constant shifted by a masked amount stays below the constant shifted by the mask.
#[Swag.Proven(.Overflow)]
func provenShiftNarrow(index: u64)->u8
{
    return cast(u8, 1_u32 << cast(u32, index % 8))
}

// The larger of a value and a constant has no upper bound.
#[Swag.Proven(.Overflow)]
func unprovenMaxNarrow(size: u64)->u32
{
    return cast(u32, Swag.max(size, 4096_u64))     // swc-expected-error {{sanity_err_unproven_guard}}
}

// The constant of the 'min' is itself past the target type.
#[Swag.Proven(.Overflow)]
func unprovenMinPastTarget(size: u64)->u32
{
    return cast(u32, Swag.min(size, 0x1_0000_0000_u64))     // swc-expected-error {{sanity_err_unproven_guard}}
}

// A wider mask lets the shifted bit leave the byte.
#[Swag.Proven(.Overflow)]
func unprovenShiftPastByte(index: u64)->u8
{
    return cast(u8, 1_u32 << cast(u32, index % 16))     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    Swag.require(provenMinNarrow(5) == 5)
    Swag.require(provenMinNarrow(5000) == 4096)
    Swag.require(provenClampNarrow(5) == 256)
    Swag.require(provenClampNarrow(300000) == 262144)
    Swag.require(provenShiftNarrow(9) == 2)
    Swag.require(unprovenMaxNarrow(5) == 4096)
    Swag.require(unprovenMinPastTarget(5) == 5)
    Swag.require(unprovenShiftPastByte(3) == 8)
}

// One shifted by a count below the width is never zero, so the mask below it does not borrow.
#[Swag.Proven(.Overflow)]
func provenLowMask(width: u32)->u64
{
    if width >= 64
    {
        return 0
    }

    return (1_u64 << width) - 1
}

// Two shifted by 63 leaves the register: the result can be zero.
#[Swag.Proven(.Overflow)]
func unprovenEvenLowMask(width: u32)->u64
{
    if width >= 64
    {
        return 0
    }

    return (2_u64 << width) - 1     // swc-expected-error {{sanity_err_unproven_guard}}
}

// A shifted one is at least one, which does not cover a subtraction of two.
#[Swag.Proven(.Overflow)]
func unprovenLowMaskMinusTwo(width: u32)->u64
{
    if width >= 64
    {
        return 0
    }

    return (1_u64 << width) - 2     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    Swag.require(provenLowMask(3) == 7)
    Swag.require(provenLowMask(64) == 0)
    Swag.require(unprovenEvenLowMask(3) == 15)
    Swag.require(unprovenLowMaskMinusTwo(3) == 6)
}

// An entry of a constant table is at most its largest entry, here below the size of the
// array it indexes.
const ProvenOrder:        [19] u8 = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
const ProvenOrderPastEnd: [19] u8 = [16, 17, 19, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

#[Swag.Proven(.BoundCheck)]
func provenTableIndex(sizes: [19] u8, i: u64)->u8
{
    if i >= 19
    {
        return 0
    }

    return sizes[ProvenOrder[i]]
}

// One entry of the table is past the end of the array.
#[Swag.Proven(.BoundCheck)]
func unprovenTablePastEnd(sizes: [19] u8, i: u64)->u8
{
    if i >= 19
    {
        return 0
    }

    return sizes[ProvenOrderPastEnd[i]]     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    var sizes: [19] u8
    sizes[16] = 3
    Swag.require(provenTableIndex(sizes, 0) == 3)
    Swag.require(unprovenTablePastEnd(sizes, 0) == 3)
}

// A slice a call returns into the frame is read back for its test and again for each
// access: with nothing written between them, both reads see the same count.
struct ProvenStream
{
    data: [..] const u8
}

impl ProvenStream
{
    #[Swag.NoInline]
    mtd remaining()->[..] const u8 => .data
}

#[Swag.Proven(.BoundCheck)]
func provenFrameSliceTest(stream: *ProvenStream)->bool
{
    let bytes = stream.remaining()
    return bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
}

#[Swag.Proven(.BoundCheck)]
func provenFrameSliceLoop(stream: *ProvenStream)->u8
{
    var one = stream.remaining()
    while one.count and one[0] != '#'
    {
        one = one[1 to]
    }

    return one.count ? one[0] : 0
}

// A call between the test and the access may rewrite the frame the slice lives in.
#[Swag.Proven(.BoundCheck)]
func unprovenFrameSliceAfterCall(stream: *ProvenStream)->u8
{
    var one = stream.remaining()
    if one.count == 0
    {
        return 0
    }

    one = stream.remaining()
    return one[0]     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    let bytes:  [4] u8 = [0xEF, 0xBB, 0xBF, '#']
    var stream: ProvenStream
    stream.data = bytes
    Swag.require(provenFrameSliceTest(ref stream))
    Swag.require(provenFrameSliceLoop(ref stream) == '#')
    Swag.require(unprovenFrameSliceAfterCall(ref stream) == 0xEF)
}

// A string the function returns lives behind the result pointer, spilled to a frame slot:
// each access reloads that pointer, and the slice it reaches still holds the tested count.
#[Swag.NoInline]
func provenEat(text: string)->string => text

#[Swag.NoInline]
func provenSkip(text: string)->string => text[1 to]

#[Swag.Proven(.BoundCheck)]
func provenResultSliceTest(text: string, again: bool)->string
{
    var one = provenEat(text)
    if again
    {
        one = provenEat(one)
    }

    if not one.count or one[0] != '{'
    {
        return ""
    }

    one = provenSkip(one)
    return one
}

// A call between the test and the access may rewrite the result the slice lives in.
#[Swag.Proven(.BoundCheck)]
func unprovenResultSliceAfterCall(text: string)->string
{
    var one = provenEat(text)
    if not one.count
    {
        return ""
    }

    one = provenSkip(one)
    if one[0] != '{'     // swc-expected-error {{sanity_err_unproven_guard}}
    {
        return ""
    }

    return one
}

#test
{
    Swag.require(provenResultSliceTest("{a", false) == "a")
    Swag.require(provenResultSliceTest("a", true) == "")
    Swag.require(unprovenResultSliceAfterCall("a{b") == "{b")
}

// An element tested in place and read again at the same index keeps its tested value when
// nothing is written between: the decrement of a nonzero slot does not borrow.
#[Swag.Proven(.Overflow)]
func provenIndexedCellDecrement(seen: [..] u32, slot: u64)->u32
{
    if slot >= seen.count
    {
        return 0
    }

    if seen[slot]
    {
        return seen[slot] - 1
    }

    return 0
}

// A store to the array between the test and the read may change the element.
#[Swag.Proven(.Overflow)]
func unprovenIndexedCellAfterStore(seen: [..] u32, slot: u64, other: u64)->u32
{
    if slot >= seen.count or other >= seen.count
    {
        return 0
    }

    if seen[slot]
    {
        seen[other] = 0
        return seen[slot] - 1     // swc-expected-error {{sanity_err_unproven_guard}}
    }

    return 0
}

#test
{
    var seen: [4] u32 = [0, 2, 0, 5]
    Swag.require(provenIndexedCellDecrement(seen, 1) == 1)
    Swag.require(provenIndexedCellDecrement(seen, 0) == 0)
    Swag.require(unprovenIndexedCellAfterStore(seen, 3, 0) == 4)
}

// A value computed with a dword subtraction is tested as a dword and indexes as a qword: the
// subtraction cleared the upper half, so the test decides the index.
const ProvenBase: [29] u16 = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]

#[Swag.Proven(.BoundCheck)]
func provenRebasedIndex(raw: u32)->u16
{
    let value = raw - 257
    if value >= 29
    {
        return 0
    }

    return ProvenBase[value]
}

#[Swag.Proven(.BoundCheck)]
func provenRebasedMutableIndex(raw: u32)->u16
{
    var value = raw
    value -= 257
    if value >= 29
    {
        return 0
    }

    return ProvenBase[value]
}

// The test admits the value 29, one past the table.
#[Swag.Proven(.BoundCheck)]
func unprovenRebasedIndex(raw: u32)->u16
{
    let value = raw - 257
    if value > 29
    {
        return 0
    }

    return ProvenBase[value]     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    Swag.require(provenRebasedIndex(260) == 6)
    Swag.require(provenRebasedIndex(300) == 0)
    Swag.require(provenRebasedMutableIndex(257) == 3)
    Swag.require(unprovenRebasedIndex(257) == 3)
}

// A minimum never exceeds the value it bounds: subtracting it cannot borrow.
#[Swag.Proven(.Overflow)]
func provenMinSubtract(size: u64)->u64
{
    let amount = Swag.min(size, 16)
    return size - amount
}

// A copy loop that takes at most a chunk of what remains.
#[Swag.Proven(.Overflow)]
func provenMinChunks(size: u64)->u64
{
    var remaining = size
    var chunks    = 0_u32
    while remaining and chunks < 1000
    {
        let amount = Swag.min(remaining, 16)
        remaining -= amount
        chunks    += 1
    }

    return remaining
}

// The minimum of another value says nothing about this one.
#[Swag.Proven(.Overflow)]
func unprovenMinOfOther(size, other: u64)->u64
{
    let amount = Swag.min(other, 16)
    return size - amount     // swc-expected-error {{sanity_err_unproven_guard}}
}

// A maximum is at least the value, not at most it.
#[Swag.Proven(.Overflow)]
func unprovenMaxSubtract(size: u64)->u64
{
    let amount = Swag.max(size, 16)
    return size - amount     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    Swag.require(provenMinSubtract(40) == 24)
    Swag.require(provenMinSubtract(3) == 0)
    Swag.require(provenMinChunks(40) == 0)
    Swag.require(unprovenMinOfOther(40, 10) == 30)
    Swag.require(unprovenMaxSubtract(40) == 0)
}
