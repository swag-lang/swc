#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

#assert(Slice.contains([1_u8, 2, 3], 2_u8))
#assert(not Slice.contains([1_u8, 2, 3], 4_u8))

#test
{
    var empty:  maybe [..] s32 = null
    let values: [6] s32        = [1, 3, 5, 7, 9, 11]

    Swag.require(Slice.findSorted(empty, 1) == Swag.U64.Max)
    Swag.require(Slice.findSorted(values, 1) == 0)
    Swag.require(Slice.findSorted(values, 7) == 3)
    Swag.require(Slice.findSorted(values, 11) == 5)
    Swag.require(Slice.findSorted(values, 4) == Swag.U64.Max)
    Swag.require(Slice.containsSorted(values, 9))
    Swag.require(not Slice.containsSorted(values, 8))
}

#test
{
    var emptyNumbers: maybe [..] s32 = null
    var emptyBytes:   maybe [..] u8  = null
    let duplicates:   [5] s32        = [1, 3, 3, 3, 7]

    Swag.require(Slice.findLinear(emptyNumbers, 1) == Swag.U64.Max)
    Swag.require(not Slice.contains(emptyNumbers, 1))
    Swag.require(Slice.findLinear(emptyBytes, 1_u8) == Swag.U64.Max)
    Swag.require(not Slice.contains(emptyBytes, 1_u8))

    let found = Slice.findSorted(duplicates, 3)
    Swag.require(found >= 1 and found <= 3 and duplicates[found] == 3)
    Swag.require(Slice.containsSorted(duplicates, 3))
}

#test
{
    let values: [4] string = ["alpha", "beta", "gamma", "beta"]

    Swag.require(Slice.findLinear(values, "alpha") == 0)
    Swag.require(Slice.findLinear(values, "beta") == 1)
    Swag.require(Slice.findLinear(values, "missing") == Swag.U64.Max)

    Swag.require(Slice.contains(values, "gamma"))
    Swag.require(not Slice.contains(values, "delta"))
}

#test
{
    let values: [7] s32 = [1, 2, 3, 4, 5, 6, 7]

    Swag.require(Slice.findSubslice(values, [1, 2]) == 0)
    Swag.require(Slice.findSubslice(values, [3, 4, 5]) == 2)
    Swag.require(Slice.findSubslice(values, [6, 7]) == 5)
    Swag.require(Slice.findSubslice(values, [7, 8]) == Swag.U64.Max)
    Swag.require(Slice.findSubslice(values, values) == 0)
    Swag.require(Slice.findSubslice(values, values[until 0]) == 0)
}

#test
{
    let values:      [3] s32 = [4, 4, 4]
    let tooLong:     [4] s32 = [4, 4, 4, 4]
    let empty = values[until 0]
    let overlapping: [5] s32 = [1, 1, 1, 2, 1]

    Swag.require(Slice.findSubslice(empty, empty) == 0)
    Swag.require(Slice.findSubslice(values, tooLong) == Swag.U64.Max)
    Swag.require(Slice.findSubslice(values, [4, 4]) == 0)
    Swag.require(Slice.findSubslice(overlapping, [1, 1, 2]) == 1)
}

// The byte specialization handles empty and oversized inputs and a match at the last start.
#test
{
    let backing: [1] u8 = [0]
    let empty = backing[until 0]
    let tooLong: [1] u8 = [1]

    Swag.require(Slice.findSubslice(empty, empty) == 0)
    Swag.require(Slice.findSubslice(empty, tooLong) == Swag.U64.Max)

    var values: [24] u8
    for ref value in values
    {
        deref value = 0x11
    }

    let needle: [5] u8 = [1, 2, 3, 4, 5]
    for i in needle.count
    {
        values[19 + i] = needle[i]
    }

    Swag.require(Slice.findSubslice(values, needle) == 19)
}

#test
{
    var emptyA: maybe [..] s32 = null
    var emptyB: maybe [..] s32 = null
    let left:   [4] s32        = [1, 2, 3, 4]
    let same:   [4] s32        = [1, 2, 3, 4]
    let other:  [4] s32        = [1, 2, 4, 3]

    Swag.require(Slice.equals(emptyA, emptyB))
    Swag.require(Slice.equals(left, same))
    Swag.require(not Slice.equals(left, other))
    Swag.require(not Slice.equals(left, [1, 2, 3]))
}

// Byte overloads cover every lane, unaligned starts, vector tails, and long
// candidates without changing the generic operation family.
#test
{
    var values: [96] u8
    for position in 96
    {
        for ref value in values
        {
            deref value = 0x11
        }

        values[position] = 0xE7
        Swag.require(Slice.findLinear(values, 0xE7_u8) == position)
    }

    Swag.require(Slice.findLinear(values, 0xFF_u8) == Swag.U64.Max)

    for position in 96
    {
        for ref value in values
        {
            deref value = 0x11
        }

        values[position] = 0xE7
        Swag.require(Slice.contains(values, 0xE7_u8))
        Swag.require(not Slice.contains(values, 0xFF_u8))
    }

    let needle: [5] u8 = [1, 2, 3, 4, 5]
    for position in 80
    {
        for ref value in values
        {
            deref value = 0
        }

        for i in needle.count
        {
            values[position + i] = needle[i]
        }

        Swag.require(Slice.findSubslice(values, needle) == position)
    }

    // Several candidate starts in one vector must be checked until the full needle matches.
    for ref value in values
    {
        deref value = 0
    }

    values[0]  = 1
    values[1]  = 2
    values[16] = 1
    values[17] = 2
    for i in needle.count
    {
        values[31 + i] = needle[i]
    }

    Swag.require(Slice.findSubslice(values, needle) == 31)

    for ref value in values
    {
        deref value = 0x11
    }

    Swag.require(Slice.findSubslice(values, [0x11_u8, 0x12]) == Swag.U64.Max)

    var same = values
    Swag.require(Slice.equals(values, same))
    for position in 96
    {
        same[position] ^= 0xFF
        Swag.require(not Slice.equals(values, same))
        same[position] ^= 0xFF
    }

    Swag.require(Slice.equals(values[1 until 95], same[1 until 95]))
}

// Candidate starts are filtered by their first and last bytes before the full comparison:
// decoys that share both and differ in between, needles whose first and last bytes are equal,
// and every needle length up to past a vector are compared with a direct search.
#test
{
    func directSearch(values, needle: [..] const u8)->u64
    {
        if needle.count > values.count
        {
            return Swag.U64.Max
        }

        for start in values.count - needle.count + 1
        {
            if Memory.compare(values.buffer + start, needle.buffer, needle.count) == 0
            {
                return start
            }
        }

        return Swag.U64.Max
    }

    var values: [80] u8
    var needle: [20] u8
    for length in 1_u64 to 20
    {
        for i in length
        {
            needle[i] = cast(u8, 'a'_u8 + i % 3)
        }

        let pattern = needle[until length]
        for position in 0_u64 to 80 - length
        {
            for ref value in values
            {
                deref value = 'a'_u8
            }

            // A decoy every seven bytes matches the first and last bytes only.
            if length > 2
            {
                var decoy = 0_u64
                while decoy + length <= values.count
                {
                    for i in length
                    {
                        values[decoy + i] = needle[i]
                    }

                    values[decoy + length / 2] = 'z'_u8
                    decoy += 7
                }
            }

            for i in length
            {
                values[position + i] = needle[i]
            }

            Swag.require(Slice.findSubslice(values, pattern) == directSearch(values, pattern))
        }
    }

    let twins: [3] u8 = ['x', 'y', 'x']
    var text:  [40] u8
    for ref value in text
    {
        deref value = 'x'_u8
    }

    Swag.require(Slice.findSubslice(text, twins) == Swag.U64.Max)
    text[37] = 'y'_u8
    Swag.require(Slice.findSubslice(text, twins) == 36)
}
