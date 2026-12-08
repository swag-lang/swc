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
