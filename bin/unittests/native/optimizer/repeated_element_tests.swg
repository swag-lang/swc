#global private
using Swag

// One element tested several times is read once, and a case that covers a range is one compare.
// Every byte goes through a scanner that classifies runs, at both ends of each range, against
// the same classification written on a table. A store between two tests of an element must be
// seen by the second one.

struct Counts
{
    letters: u32
    digits:  u32
    blanks:  u32
    others:  u32
    runs:    u32
}

#[Swag.Optimize(true), Swag.NoInline]
func scan(text: [..] const u8)->Counts
{
    var result: Counts
    var i = 0_u64
    while i < text.count
    {
        switch text[i]
        {
        case ' ', '\t' to '\n':
            result.blanks += 1
            i += 1

        case '0' to '9':
            result.runs += 1
            while i < text.count and text[i] >= '0' and text[i] <= '9'
            {
                result.digits += 1
                i += 1
            }

        case 'a' to 'z', 'A' to 'Z', '_', 0xC0 to 0xFF:
            result.runs += 1
            while i < text.count and
                  ((text[i] >= 'a' and text[i] <= 'z') or
                   (text[i] >= 'A' and text[i] <= 'Z') or
                   text[i] == '_' or
                   text[i] >= 0xC0)
            {
                result.letters += 1
                i += 1
            }

        default:
            result.others += 1
            i += 1
        }
    }

    return result
}

#[Swag.Optimize(true), Swag.NoInline]
func signedRegion(values: [..] const s32, at: u64)->s32
{
    switch values[at]
    {
    case -20 to -5:       return values[at] * 3
    case -4 to 4:         return values[at] + 100
    case 5 to 2000000000: return values[at] - 7
    default:              return 0
    }
}

// The write may reach the element the second test reads.
#[Swag.Optimize(true), Swag.NoInline]
func testAroundStore(values: [*] u8, at, written: u64)->u32
{
    if values[at] < 10
    {
        return 1
    }

    values[written] = 5
    if values[at] > 100
    {
        return 2
    }

    return values[at] == 5 ? 3 : 4
}

// Signed and unsigned orders of one byte.
#[Swag.Optimize(true), Swag.NoInline]
func bothOrders(bytes: [*] const s8, at: u64)->u32
{
    let asUnsigned = cast([*] const u8, bytes)
    var result     = 0_u32
    if asUnsigned[at] < 0x80
    {
        result += 1
    }

    if bytes[at] < 3
    {
        result += 2
    }

    if asUnsigned[at] > 0xF0
    {
        result += 4
    }

    return result
}

#test
{
    var text:     [512] u8
    var expected: Counts
    var previous = 0_u32
    for i in 512
    {
        let c = cast(u8, (i * 37 + i / 256) & 0xFF)
        text[i] = c
        var kind = 0_u32
        if c == 32 or c == 9 or c == 10
        {
            expected.blanks += 1
        }
        else if c >= 48 and c <= 57
        {
            kind = 1
            expected.digits += 1
        }
        else if (c >= 97 and c <= 122) or (c >= 65 and c <= 90) or c == 95 or c >= 0xC0
        {
            kind = 2
            expected.letters += 1
        }
        else
        {
            expected.others += 1
        }

        if kind and kind != previous
        {
            expected.runs += 1
        }

        previous = kind
    }

    let found = scan(text)
    Swag.require(found.blanks == expected.blanks)
    Swag.require(found.digits == expected.digits)
    Swag.require(found.letters == expected.letters)
    Swag.require(found.others == expected.others)
    Swag.require(found.runs == expected.runs)
}

#test
{
    let values:  [10] s32 = [-21, -20, -5, -4, 4, 5, 2000000000, 2000000001, -2147483648, 0]
    let results: [10] s32 = [0, -60, -15, 96, 104, -2, 1999999993, 0, 0, 100]
    for i in 10
    {
        Swag.require(signedRegion(values, i) == results[i])
    }
}

#test
{
    var values: [4] u8 = [3, 50, 150, 200]
    Swag.require(testAroundStore(values.buffer, 0, 1) == 1)
    Swag.require(values[1] == 50)
    Swag.require(testAroundStore(values.buffer, 2, 1) == 2)
    Swag.require(values[1] == 5)
    Swag.require(testAroundStore(values.buffer, 2, 2) == 3)
    values[2] = 60
    Swag.require(testAroundStore(values.buffer, 2, 3) == 4)
}

#test
{
    let bytes:   [5] s8  = [0, 3, 127, -128, -1]
    let results: [5] u32 = [3, 1, 1, 2, 6]
    for i in 5
    {
        Swag.require(bothOrders(bytes.buffer, i) == results[i])
    }
}
