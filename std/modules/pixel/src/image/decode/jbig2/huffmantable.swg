#global namespace Jbig2
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core, Core.Errors

// T.88 Huffman fields use most-significant-bit first order.
internal struct HuffmanBits
{
    data: [..] const u8
    pos:  u64
}

internal impl HuffmanBits
{
    mtd read(count: u32)->u32 fail
    {
        if count > .data.count * 8 - .pos
        {
            fail InvalidFormatError{"JBIG2 Huffman data ends mid-code"}
        }

        var value: u32
        var left = count
        while left
        {
            let offset = cast(u32, .pos & 7)
            let take   = Math.min(left, 8 - offset)
            let byte   = cast(u32, .data[.pos / 8])
            value = (value << take) | ((byte >> (8 - offset - take)) & ((1_u32 << take) - 1))
            .pos  += take
            left  -= take
        }

        return value
    }

    mtd align()
    {
        .pos = (.pos + 7) & ~7_u64
    }

    mtd takeBytes(count: u64)->[..] const u8 fail
    {
        Swag.assert((.pos & 7) == 0)
        let offset = .pos / 8
        if count > .data.count - offset
        {
            fail InvalidFormatError{"JBIG2 collective bitmap is truncated"}
        }

        .pos += count * 8
        return .data[offset until offset + count]
    }
}

internal struct HuffmanRange
{
    prefix, extra: u8
    base:          s64
    subtract:      bool
    outOfBand:     bool
}

private struct CodeRange
{
    first, count, index: u32
}

internal struct HuffmanTable
{
    private
    {
        codes:   [32] CodeRange
        ranges:  Array!{HuffmanRange}
        longest: u32
    }
}

internal impl HuffmanTable
{
    // Canonical prefixes follow increasing length, then declaration order.
    func compile(ranges: [..] const HuffmanRange)->HuffmanTable fail
    {
        var result: #returntype
        for range in ranges where range.prefix
        {
            result.codes[range.prefix].count += 1
            result.longest = Math.max(result.longest, cast(u32, range.prefix))
        }

        var first, index: u32
        for length in 1 to result.longest
        {
            let codes = ref result.codes[length]
            codes.first = first
            codes.index = index
            if first + codes.count > 1_u32 << length
            {
                fail InvalidFormatError{"JBIG2 Huffman prefixes oversubscribe the code space"}
            }

            first = (first + codes.count) << 1
            index += codes.count
        }

        result.ranges.resize(index)
        var used: [32] u32
        for range in ranges where range.prefix
        {
            let entry = ref result.codes[range.prefix]
            result.ranges[entry.index + used[range.prefix]] = range
            used[range.prefix] += 1
        }

        return #move result
    }

    mtd const read(bits: *HuffmanBits)->s64 fail
    {
        var prefix: u32
        for length in 1 to .longest
        {
            prefix = (prefix << 1) | (try bits.read(1))
            let codes = ref .codes[length]
            if prefix < codes.first or prefix - codes.first >= codes.count
            {
                continue
            }

            let range = ref .ranges[codes.index + prefix - codes.first]
            if range.outOfBand
            {
                return OutOfBand
            }

            let extra = cast(s64, try bits.read(range.extra))
            return range.subtract ? range.base - extra : range.base + extra
        }

        fail InvalidFormatError{"JBIG2 Huffman prefix has no code"}
    }
}

// Decode a value for a field that cannot mark the end of a class or strip.
internal func requiredHuffman(table: *const HuffmanTable, bits: *HuffmanBits)->s64 fail
{
    let value = try table.read(bits)
    if value == OutOfBand
    {
        fail InvalidFormatError{"JBIG2 Huffman value unexpectedly ended a run"}
    }

    return value
}

// ITU-T T.88 Table B.1.
internal const HuffmanB1: [4] HuffmanRange =
    [{1, 4, 0}, {2, 8, 16}, {3, 16, 272}, {3, 32, 65808}]

// ITU-T T.88 Table B.2.
internal const HuffmanB2: [7] HuffmanRange =
    [{1, 0, 0}, {2, 0, 1}, {3, 0, 2}, {4, 3, 3}, {5, 6, 11},
     {6, 32, 75}, {6, 0, 0, outOfBand: true}]

// ITU-T T.88 Table B.3.
internal const HuffmanB3: [9] HuffmanRange =
    [{8, 8, -256}, {1, 0, 0}, {2, 0, 1}, {3, 0, 2}, {4, 3, 3},
     {5, 6, 11}, {8, 32, -257, subtract: true}, {7, 32, 75}, {6, 0, 0, outOfBand: true}]

// ITU-T T.88 Table B.4.
internal const HuffmanB4: [6] HuffmanRange =
    [{1, 0, 1}, {2, 0, 2}, {3, 0, 3}, {4, 3, 4}, {5, 6, 12},
     {5, 32, 76}]

// ITU-T T.88 Table B.5.
internal const HuffmanB5: [8] HuffmanRange =
    [{7, 8, -255}, {1, 0, 1}, {2, 0, 2}, {3, 0, 3}, {4, 3, 4},
     {5, 6, 12}, {7, 32, -256, subtract: true}, {6, 32, 76}]

// ITU-T T.88 Table B.6.
internal const HuffmanB6: [14] HuffmanRange =
    [{5, 10, -2048}, {4, 9, -1024}, {4, 8, -512}, {4, 7, -256}, {5, 6, -128},
     {5, 5, -64}, {4, 5, -32}, {2, 7, 0}, {3, 7, 128}, {3, 8, 256},
     {4, 9, 512}, {4, 10, 1024}, {6, 32, -2049, subtract: true}, {6, 32, 2048}]

// ITU-T T.88 Table B.7.
internal const HuffmanB7: [15] HuffmanRange =
    [{4, 9, -1024}, {3, 8, -512}, {4, 7, -256}, {5, 6, -128}, {5, 5, -64},
     {4, 5, -32}, {4, 5, 0}, {5, 5, 32}, {5, 6, 64}, {4, 7, 128},
     {3, 8, 256}, {3, 9, 512}, {3, 10, 1024}, {5, 32, -1025, subtract: true}, {5, 32, 2048}]

// ITU-T T.88 Table B.8.
internal const HuffmanB8: [21] HuffmanRange =
    [{8, 3, -15}, {9, 1, -7}, {8, 1, -5}, {9, 0, -3}, {7, 0, -2},
     {4, 0, -1}, {2, 1, 0}, {5, 0, 2}, {6, 0, 3}, {3, 4, 4},
     {6, 1, 20}, {4, 4, 22}, {4, 5, 38}, {5, 6, 70}, {5, 7, 134},
     {6, 7, 262}, {7, 8, 390}, {6, 10, 646}, {9, 32, -16, subtract: true}, {9, 32, 1670},
     {2, 0, 0, outOfBand: true}]

// ITU-T T.88 Table B.9.
internal const HuffmanB9: [22] HuffmanRange =
    [{8, 4, -31}, {9, 2, -15}, {8, 2, -11}, {9, 1, -7}, {7, 1, -5},
     {4, 1, -3}, {3, 1, -1}, {3, 1, 1}, {5, 1, 3}, {6, 1, 5},
     {3, 5, 7}, {6, 2, 39}, {4, 5, 43}, {4, 6, 75}, {5, 7, 139},
     {5, 8, 267}, {6, 8, 523}, {7, 9, 779}, {6, 11, 1291}, {9, 32, -32, subtract: true},
     {9, 32, 3339}, {2, 0, 0, outOfBand: true}]

// ITU-T T.88 Table B.10.
internal const HuffmanB10: [21] HuffmanRange =
    [{7, 4, -21}, {8, 0, -5}, {7, 0, -4}, {5, 0, -3}, {2, 2, -2},
     {5, 0, 2}, {6, 0, 3}, {7, 0, 4}, {8, 0, 5}, {2, 6, 6},
     {5, 5, 70}, {6, 5, 102}, {6, 6, 134}, {6, 7, 198}, {6, 8, 326},
     {6, 9, 582}, {6, 10, 1094}, {7, 11, 2118}, {8, 32, -22, subtract: true}, {8, 32, 4166},
     {2, 0, 0, outOfBand: true}]

// ITU-T T.88 Table B.11.
internal const HuffmanB11: [13] HuffmanRange =
    [{1, 0, 1}, {2, 1, 2}, {4, 0, 4}, {4, 1, 5}, {5, 1, 7},
     {5, 2, 9}, {6, 2, 13}, {7, 2, 17}, {7, 3, 21}, {7, 4, 29},
     {7, 5, 45}, {7, 6, 77}, {7, 32, 141}]

// ITU-T T.88 Table B.12.
internal const HuffmanB12: [13] HuffmanRange =
    [{1, 0, 1}, {2, 0, 2}, {3, 1, 3}, {5, 0, 5}, {5, 1, 6},
     {6, 1, 8}, {7, 0, 10}, {7, 1, 11}, {7, 2, 13}, {7, 3, 17},
     {7, 4, 25}, {8, 5, 41}, {8, 32, 73}]

// ITU-T T.88 Table B.13.
internal const HuffmanB13: [13] HuffmanRange =
    [{1, 0, 1}, {3, 0, 2}, {4, 0, 3}, {5, 0, 4}, {4, 1, 5},
     {3, 3, 7}, {6, 1, 15}, {6, 2, 17}, {6, 3, 21}, {6, 4, 29},
     {6, 5, 45}, {7, 6, 77}, {7, 32, 141}]
