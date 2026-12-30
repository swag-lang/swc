#global #[Swag.StrictSafety]
#global private

using Swag

func firstNonAsciiRune(text: string)->rune
{
    Utf8.visitRunes(text) #code(c, _, _)
    {
        if c < 0x80
        {
            continue
        }

        return c
    }

    return 0
}

func scalarUtf8FromUtf16(dest: [..] u8, src: [..] const u16)->u64
{
    var count = 0_u64
    var at    = 0_u64
    while at < src.count
    {
        let {c, eat} = Utf16.decodeRune(src[at to])
        let eatDest  = Utf8.encodeRune(dest[count until], c)
        at    += eat
        count += eatDest
    }

    return count
}

func scalarUtf8FromUnicode(dest: [..] u8, src: [..] const rune)->u64
{
    var count = 0_u64
    for value in src
    {
        count += Utf8.encodeRune(dest[count until dest.count], value)
    }

    return count
}

func utf8SequenceAfterAsciiPrefixIsValid(prefixLength: u64, sequence: [..] const u8)->bool
{
    var bytes: [32] u8
    for i in bytes.count
    {
        bytes[i] = 'a'
    }

    for value, index in sequence
    {
        bytes[prefixLength + index] = value
    }

    let count = prefixLength + sequence.count + 8
    return Utf8.isValid(bytes[until count])
}

#test
{
    var bytes: [4] u8

    Swag.require(Utf8.encodeRune(bytes, 'A'_rune) == 1)
    Swag.require(bytes[0] == 0x41)

    Swag.require(Utf8.encodeRune(bytes, '\u00E9'_rune) == 2)
    Swag.require(bytes[0] == 0xC3)
    Swag.require(bytes[1] == 0xA9)

    Swag.require(Utf8.encodeRune(bytes, '\u20AC'_rune) == 3)
    Swag.require(bytes[0] == 0xE2)
    Swag.require(bytes[1] == 0x82)
    Swag.require(bytes[2] == 0xAC)

    Swag.require(Utf8.encodeRune(bytes, '\U0001F642'_rune) == 4)
    Swag.require(bytes[0] == 0xF0)
    Swag.require(bytes[1] == 0x9F)
    Swag.require(bytes[2] == 0x99)
    Swag.require(bytes[3] == 0x82)

    Swag.require(Utf8.encodeRune(bytes, 0xD800_rune) == 3)
    Swag.require(bytes[0] == 0xEF)
    Swag.require(bytes[1] == 0xBF)
    Swag.require(bytes[2] == 0xBD)

    Swag.require(Utf8.isValidRune(0))
    Swag.require(Utf8.isValidRune(Utf8.MaxRune))
    Swag.require(not Utf8.isValidRune(0xD800_rune))
    Swag.require(not Utf8.isValidRune(0x110000_rune))
}

#test
{
    let expected        = "A\u00E9\u20AC\U0001F642"
    let runes: [4] rune = ['A'_rune, '\u00E9'_rune, '\u20AC'_rune, '\U0001F642'_rune]
    let utf16: [5] u16  = [0x0041, 0x00E9, 0x20AC, 0xD83D, 0xDE42]

    var dest: [16] u8
    var count = Utf8.fromUnicode(dest, runes)
    Swag.require(count == expected.count)
    Swag.require(Slice.equals(dest[0 until count], expected[0 until count]))
    Swag.require(isExactString(Utf8.fromUnicode(runes), expected))

    count = Utf8.fromUtf16(dest, utf16)
    Swag.require(count == expected.count)
    Swag.require(Slice.equals(dest[0 until count], expected[0 until count]))
    Swag.require(isExactString(Utf8.fromUtf16(utf16), expected))

    let invalidUtf16: [1] u16 = [0xD800]
    count = Utf8.fromUtf16(dest, invalidUtf16)
    Swag.require(count == 3)
    Swag.require(dest[0] == 0xEF)
    Swag.require(dest[1] == 0xBF)
    Swag.require(dest[2] == 0xBD)
}

// Homogeneous two- and three-byte runs exercise every packed BMP path in both source
// representations, across every vector tail.
#test
{
    var runes:    [80] rune
    var utf16:    [80] u16
    var actual:   [320] u8
    var expected: [320] u8
    for index in runes.count
    {
        let value = 0x80 + (index * 37 % 0x780)
        runes[index] = cast(rune, value)
        utf16[index] = cast(u16, value)
    }

    for length in 66_u64
    {
        for index in actual.count
        {
            actual[index]   = 0xA5
            expected[index] = 0xA5
        }

        let runeSlice     = runes[until length]
        var actualCount   = Utf8.fromUnicode(actual, runeSlice)
        var expectedCount = scalarUtf8FromUnicode(expected, runeSlice)
        Swag.require(actualCount == expectedCount)
        Swag.require(Slice.equals(actual[0 to], expected[0 to]))

        for index in actual.count
        {
            actual[index]   = 0xA5
            expected[index] = 0xA5
        }

        let utf16Slice = utf16[until length]
        actualCount   = Utf8.fromUtf16(actual, utf16Slice)
        expectedCount = scalarUtf8FromUtf16(expected, utf16Slice)
        Swag.require(actualCount == expectedCount)
        Swag.require(Slice.equals(actual[0 to], expected[0 to]))
    }
}

#test
{
    var runes:    [80] rune
    var utf16:    [80] u16
    var actual:   [320] u8
    var expected: [320] u8
    for index in runes.count
    {
        let value = index % 2 ? 0x0800 + index * 997 % 0xD000 : 0xE000 + index * 613 % 0x2000
        runes[index] = cast(rune, value)
        utf16[index] = cast(u16, value)
    }

    for length in 66_u64
    {
        for index in actual.count
        {
            actual[index]   = 0xA5
            expected[index] = 0xA5
        }

        let runeSlice     = runes[until length]
        var actualCount   = Utf8.fromUnicode(actual, runeSlice)
        var expectedCount = scalarUtf8FromUnicode(expected, runeSlice)
        Swag.require(actualCount == expectedCount)
        Swag.require(Slice.equals(actual[0 to], expected[0 to]))

        for index in actual.count
        {
            actual[index]   = 0xA5
            expected[index] = 0xA5
        }

        let utf16Slice = utf16[until length]
        actualCount   = Utf8.fromUtf16(actual, utf16Slice)
        expectedCount = scalarUtf8FromUtf16(expected, utf16Slice)
        Swag.require(actualCount == expectedCount)
        Swag.require(Slice.equals(actual[0 to], expected[0 to]))
    }
}

// Four-byte rune runs and their UTF-16 surrogate-pair representation use different source
// geometries, so both are compared to the scalar conversion independently.
#test
{
    var runes:    [80] rune
    var utf16:    [160] u16
    var actual:   [320] u8
    var expected: [320] u8
    for index in runes.count
    {
        let value = 0x10000 + index * 7919 % 0x100000
        runes[index] = cast(rune, value)
        let surrogate = value - 0x10000
        utf16[2 * index]     = cast(u16, (0xD800 + (surrogate >> 10)))
        utf16[2 * index + 1] = cast(u16, (0xDC00 + (surrogate & 0x3FF)))
    }

    for length in 66_u64
    {
        for index in actual.count
        {
            actual[index]   = 0xA5
            expected[index] = 0xA5
        }

        let runeSlice     = runes[until length]
        var actualCount   = Utf8.fromUnicode(actual, runeSlice)
        var expectedCount = scalarUtf8FromUnicode(expected, runeSlice)
        Swag.require(actualCount == expectedCount)
        Swag.require(Slice.equals(actual[0 to], expected[0 to]))

        for index in actual.count
        {
            actual[index]   = 0xA5
            expected[index] = 0xA5
        }

        let utf16Slice = utf16[until 2 * length]
        actualCount   = Utf8.fromUtf16(actual, utf16Slice)
        expectedCount = scalarUtf8FromUtf16(expected, utf16Slice)
        Swag.require(actualCount == expectedCount)
        Swag.require(Slice.equals(actual[0 to], expected[0 to]))
    }
}

// A malformed value in any lane must leave the whole block to the scalar decoder without
// disturbing the valid surrogate pairs around it.
#test
{
    var source:   [32] u16
    var actual:   [128] u8
    var expected: [128] u8
    for index in 16
    {
        source[2 * index]     = 0xD83D
        source[2 * index + 1] = 0xDE42
    }

    for interruption in 24
    {
        source[interruption] = 0x0041
        for index in actual.count
        {
            actual[index]   = 0xA5
            expected[index] = 0xA5
        }

        let actualCount   = Utf8.fromUtf16(actual, source)
        let expectedCount = scalarUtf8FromUtf16(expected, source)
        Swag.require(actualCount == expectedCount)
        Swag.require(Slice.equals(actual[0 to], expected[0 to]))
        source[interruption] = interruption % 2 ? 0xDE42 : 0xD83D
    }
}

// Exercise every tail around the eight-lane pack and every possible interruption of a long
// ASCII run. The untouched sentinel bytes are part of the comparison.
#test
{
    var source:   [80] u16
    var actual:   [320] u8
    var expected: [320] u8
    for index in source.count
    {
        source[index] = cast(u16, ('a' + index % 26))
    }

    for idx in 66
    {
        for index in actual.count
        {
            actual[index]   = 0xA5
            expected[index] = 0xA5
        }

        let src           = source[until idx]
        let actualCount   = Utf8.fromUtf16(actual, src)
        let expectedCount = scalarUtf8FromUtf16(expected, src)
        Swag.require(actualCount == expectedCount)
        Swag.require(Slice.equals(actual[0 to], expected[0 to]))
    }

    for index in 48
    {
        for idx in source.count
        {
            source[idx] = cast(u16, ('a' + idx % 26))
        }

        source[index] = 0x20AC
        for idx in actual.count
        {
            actual[idx]   = 0xA5
            expected[idx] = 0xA5
        }

        let src           = source[until 64]
        let actualCount   = Utf8.fromUtf16(actual, src)
        let expectedCount = scalarUtf8FromUtf16(expected, src)
        Swag.require(actualCount == expectedCount)
        Swag.require(Slice.equals(actual[0 to], expected[0 to]))
    }
}

#test
{
    let text     = "A\u00E9\u20AC\U0001F642"
    var {c, eat} = Utf8.decodeRune(text)
    Swag.require(c == 'A'_rune)
    Swag.require(eat == 1)

    destructure {c, eat} = Utf8.decodeRune(text[1 until text.count])
    Swag.require(c == '\u00E9'_rune)
    Swag.require(eat == 2)

    destructure {c, eat} = Utf8.decodeRune(text[3 until text.count])
    Swag.require(c == '\u20AC'_rune)
    Swag.require(eat == 3)

    destructure {c, eat} = Utf8.decodeRune(text[6 until text.count])
    Swag.require(c == '\U0001F642'_rune)
    Swag.require(eat == 4)

    destructure {c, eat} = Utf8.decodeLastRune(text)
    Swag.require(c == '\U0001F642'_rune)
    Swag.require(eat == 4)

    destructure {c, eat} = Utf8.decodeLastRune(text[0 until 6])
    Swag.require(c == '\u20AC'_rune)
    Swag.require(eat == 3)

    let emptyText = cast([..] const u8, "")
    destructure {c, eat} = Utf8.decodeRune(emptyText)
    Swag.require(c == Utf8.RuneError)
    Swag.require(eat == 0)

    destructure {c, eat} = Utf8.decodeLastRune(emptyText)
    Swag.require(c == Utf8.RuneError)
    Swag.require(eat == 0)
}

#test
{
    let invalidStart: [1] u8 = [0x80]
    let truncated:    [2] u8 = [0xE2, 0x82]
    let overlong:     [2] u8 = [0xC0, 0xAF]
    let surrogate:    [3] u8 = [0xED, 0xA0, 0x80]

    Swag.require(not Utf8.isValid(invalidStart))
    Swag.require(not Utf8.isValid(truncated))
    Swag.require(not Utf8.isValid(overlong))
    Swag.require(not Utf8.isValid(surrogate))

    var {c, eat} = Utf8.decodeRune(invalidStart)
    Swag.require(c == Utf8.RuneError)
    Swag.require(eat == 1)

    destructure {c, eat} = Utf8.decodeRune(truncated)
    Swag.require(c == Utf8.RuneError)
    Swag.require(eat == 1)

    destructure {c, eat} = Utf8.decodeLastRune(truncated)
    Swag.require(c == Utf8.RuneError)
    Swag.require(eat == 1)

    Swag.require(Utf8.countBytesAt(invalidStart) == 1)
    Swag.require(Utf8.countBytesAt(truncated) == 1)
    Swag.require(Utf8.countRunes(invalidStart) == 1)
}

#test
{
    let unalignedAscii: [9] u8 = ['x', 'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h']
    Swag.require(Utf8.isValid(unalignedAscii[1 until 9]))
}

#test
{
    Swag.require(Utf8.isValid("abcdefghijklmnopqrstuvwxyz"))

    let invalidStart: [1] u8  = [0x80]
    let truncated:    [2] u8  = [0xE2, 0x82]
    let overlong:     [2] u8  = [0xC0, 0xAF]
    let surrogate:    [3] u8  = [0xED, 0xA0, 0x80]
    let prefixes:     [2] u64 = [8, 9]

    for prefixLength in prefixes
    {
        Swag.require(not utf8SequenceAfterAsciiPrefixIsValid(prefixLength, invalidStart))
        Swag.require(not utf8SequenceAfterAsciiPrefixIsValid(prefixLength, truncated))
        Swag.require(not utf8SequenceAfterAsciiPrefixIsValid(prefixLength, overlong))
        Swag.require(not utf8SequenceAfterAsciiPrefixIsValid(prefixLength, surrogate))
    }

    let validFourByte: [4] u8  = [0xF0, 0x9F, 0x99, 0x82]
    let validPrefixes: [3] u64 = [7, 8, 9]
    for prefixLength in validPrefixes
    {
        Swag.require(utf8SequenceAfterAsciiPrefixIsValid(prefixLength, validFourByte))
    }
}

// Vector edges keep complete runes together and report the first byte of an invalid rune.
#test
{
    func check(bytes: [..] const u8, prefix: u64)
    {
        Swag.require(Utf8.validPrefixLength(bytes) == prefix)
        Swag.require(Utf8.isValid(bytes) == (prefix == bytes.count))
    }

    const VectorSize = 16_u64
    const AsciiEdges = [30_u64, 31, 32, 33, 34, 62, 63, 64, 65, 66,
                        126, 127, 128, 129, 130, 255, 256, 257]
    const Dense    = "\u07FF\u0800\uD7FF\uE000\U00010000\U0010FFFF"
    const Mixed    = "\u00E9A\u20ACB\U0001F642C"
    const Padding  = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    const Complete = ["\u00A2", "\u0800", "\U0010FFFF"]
    const Invalid: [6][4] u8 = [
        [0xE0, 0x9F, 0x80, 'a'],
        [0xED, 0xA0, 0x80, 'a'],
        [0xF0, 0x8F, 0xBF, 0xBF],
        [0xF4, 0x90, 0x80, 0x80],
        [0x80, ' ', 'b', 'c'],
        [0xF0, 0x9F, 0x99, 'X']]

    func checkSequences(prefix: string, offset: u64)
    {
        for value in Complete
        {
            let text = String.join(prefix, value, " ", Dense, Mixed, Dense)

            // Drop the sentinel so validation starts at an unaligned address.
            let bytes = text.toSlice()[1 until text.count]
            check(bytes, bytes.count)
            check(bytes[until offset + value.count], offset + value.count)
            for partial in value.count - 1
            {
                check(bytes[until offset + partial + 1], offset)
            }
        }

        for value in Invalid
        {
            let text = String.join(prefix, cast(string, value[0 to]), Dense)
            check(text.toSlice()[1 until text.count], offset)
        }
    }

    let dense = String.join(Dense, Dense, Dense)
    check(dense.toSlice(), dense.count)

    for alignment in VectorSize + 3
    {
        let offset = VectorSize - 1 + alignment
        checkSequences(String.join("!", Mixed, Padding[until offset - Mixed.count]), offset)
    }

    // A pure ASCII prefix isolates the first high byte near vector and block boundaries.
    let storage = String.join("!", Padding, Padding, Padding, Padding)
    let ascii   = storage.toString()
    for offset in AsciiEdges
    {
        let prefix = ascii[until offset + 1]
        check(cast([..] const u8, prefix[1 until prefix.count]), offset)
        checkSequences(prefix, offset)
    }
}

// Dense runs report the first invalid rune across complete 30- and 32-byte blocks.
#test
{
    struct Run
    {
        lower:     string
        upper:     string
        blockSize: u64
    }

    struct Boundary
    {
        width:   u64
        valid:   [4] u8
        invalid: [4] u8
    }

    const Runs = [Run{"\u0080", "\u07FF", 32},
                  Run{"\u1000", "\uCFFF", 30},
                  Run{"\U00010000", "\U000FFFFF", 32}]
    const Boundaries = [
        Boundary{2, [0xC2, 0x80, 0, 0], [0xC2, 0xC0, 0, 0]},
        Boundary{3, [0xE0, 0xA0, 0x80, 0], [0xE0, 0x9F, 0x80, 0]},
        Boundary{3, [0xED, 0x9F, 0xBF, 0], [0xED, 0xA0, 0xBF, 0]},
        Boundary{3, [0xE1, 0x80, 0x80, 0], [0xE1, 0x80, 0xC2, 0]},
        Boundary{4, [0xF0, 0x90, 0x80, 0x80], [0xF0, 0x8F, 0x80, 0x80]},
        Boundary{4, [0xF4, 0x8F, 0xBF, 0xBF], [0xF4, 0x90, 0xBF, 0xBF]},
        Boundary{4, [0xF1, 0x90, 0x80, 0x80], [0xF1, 0x90, 0x80, 0xC2]}]

    var mixed: Array!{u8}
    for run in Runs
    {
        let width = run.lower.count
        let edge  = 4 * run.blockSize
        var source: Array!{u8}
        for index in (edge + run.blockSize) / width
        {
            let unit = index & 1 ? run.upper : run.lower
            source.add(cast([..] const u8, unit))
        }

        Swag.require(Utf8.isValid(source.toSlice()))
        let truncated = source.toSlice()[until edge + width - 1]
        Swag.require(Utf8.validPrefixLength(truncated) == edge)

        for sample in Boundaries where sample.width == width
        {
            for lane in 3_u32
            {
                let offset = edge - width + lane * width
                var input  = source
                Slice.copy(input[offset until offset + width], sample.valid[0 until width])
                Swag.require(Utf8.isValid(input.toSlice()))
                Slice.copy(input[offset until offset + width], sample.invalid[0 until width])
                Swag.require(Utf8.validPrefixLength(input.toSlice()) == offset)
                Swag.require(not Utf8.isValid(input.toSlice()))
            }
        }

        mixed.add(source.toSlice())
    }

    Swag.require(Utf8.isValid(mixed.toSlice()))
    let end = mixed.count
    mixed.add(0x80)
    Swag.require(Utf8.validPrefixLength(mixed.toSlice()) == end)
}

#test
{
    let text = "A\u00E9\u20AC\U0001F642"

    Swag.require(Utf8.isValid(text))
    Swag.require(Utf8.countRunes(text) == 4)
    Swag.require(Utf8.countBytesAt(text) == 1)
    Swag.require(Utf8.countBytesAt(text[1 until text.count]) == 2)
    Swag.require(Utf8.countBytesAt(text[3 until text.count]) == 3)
    Swag.require(Utf8.countBytesAt(text[6 until text.count]) == 4)

    var idx = Utf8.byteIndex(text, cast(Utf8.RuneIndex, 0))
    Swag.require(idx.success)
    Swag.require(idx.index == cast(Utf8.ByteOffset, 0))

    idx = Utf8.byteIndex(text, cast(Utf8.RuneIndex, 1))
    Swag.require(idx.success)
    Swag.require(idx.index == cast(Utf8.ByteOffset, 1))

    idx = Utf8.byteIndex(text, cast(Utf8.RuneIndex, 2))
    Swag.require(idx.success)
    Swag.require(idx.index == cast(Utf8.ByteOffset, 3))

    idx = Utf8.byteIndex(text, cast(Utf8.RuneIndex, 3))
    Swag.require(idx.success)
    Swag.require(idx.index == cast(Utf8.ByteOffset, 6))

    idx = Utf8.byteIndex(text, cast(Utf8.RuneIndex, 4))
    Swag.require(not idx.success)
    Swag.require(idx.index == cast(Utf8.ByteOffset, text.count))

    let empty = Utf8.byteIndex("", cast(Utf8.RuneIndex, 0))
    Swag.require(not empty.success and empty.index == cast(Utf8.ByteOffset, 0))
}

#test
{
    let text = "Core Caf\u00E9 \U0001F642"

    Swag.require(Utf8.indexOf(text, "Core") == 0)
    Swag.require(Utf8.indexOf(text, "Caf") == 5)
    Swag.require(Utf8.indexOf(text, "\u00E9") == 8)
    Swag.require(Utf8.indexOf(text, "\U0001F642") == 11)
    Swag.require(Utf8.indexOf(text, '\u00E9'_rune) == 8)
    Swag.require(Utf8.indexOf(text, "core", comparisonType: Utf8.ComparisonType.Latin1NoCase) == 0)
    Swag.require(Utf8.indexOf(text, "\u00C9", comparisonType: Utf8.ComparisonType.Latin1NoCase) == 8)
    Swag.require(Utf8.lastIndexOf(text, "\u00C9", Utf8.ComparisonType.Latin1NoCase) == 8)
    Swag.require(Utf8.indexOf(text, "missing") == Swag.U64.Max)
    Swag.require(Utf8.indexOf(text, "missing", text.count) == Swag.U64.Max)

    let byteNeedles: [2] u8 = ['f'_u8, 'x'_u8]
    Swag.require(Utf8.indexOfAny(text, byteNeedles) == 7)
    Swag.require(Utf8.indexOfAny(text, byteNeedles, 8) == Swag.U64.Max)
    Swag.require(Utf8.indexOfAny(text, byteNeedles, text.count) == Swag.U64.Max)

    let runeNeedles: [2] rune = ['\u00E9'_rune, '\U0001F642'_rune]
    Swag.require(Utf8.indexOfAny(text, runeNeedles) == 8)
    Swag.require(Utf8.indexOfAny(text, runeNeedles, 9) == 11)
    Swag.require(Utf8.indexOfAny(text, runeNeedles, text.count) == Swag.U64.Max)
}

// Search starts may equal the source length, including for empty input, but cannot pass it.
#test
{
    let empty = ""
    let byteNeedles: [1] u8   = ['x']
    let runeNeedles: [1] rune = ['x']

    Swag.require(Utf8.indexOf(empty, "x", 0) == Swag.U64.Max)
    Swag.require(Utf8.indexOf(empty, 'x', 0) == Swag.U64.Max)
    Swag.require(Utf8.indexOf(empty, '\u00E9', 0) == Swag.U64.Max)
    Swag.require(Utf8.indexOfAny(empty, byteNeedles, 0) == Swag.U64.Max)
    Swag.require(Utf8.indexOfAny(empty, runeNeedles, 0) == Swag.U64.Max)

    let text = "x"
    Swag.require(Utf8.indexOf(text, "x", text.count) == Swag.U64.Max)
    Swag.require(Utf8.indexOf(text, 'x', text.count) == Swag.U64.Max)
    Swag.require(Utf8.indexOf(text, '\u00E9', text.count) == Swag.U64.Max)
    Swag.require(Utf8.indexOfAny(text, byteNeedles, text.count) == Swag.U64.Max)
    Swag.require(Utf8.indexOfAny(text, runeNeedles, text.count) == Swag.U64.Max)

    #static if #safety(Swag.SafetyWhat.BoundCheck)
    {
        let emptyStringStart       = Swag.catchPanic(func|empty|() { discard Utf8.indexOf(empty, "x", 1) })
        let emptyRuneStart         = Swag.catchPanic(func|empty|() { discard Utf8.indexOf(empty, 'x', 1) })
        let emptyNonAsciiRuneStart = Swag.catchPanic(func|empty|() { discard Utf8.indexOf(empty, '\u00E9', 1) })
        let emptyAnyByteStart      = Swag.catchPanic(func|empty, byteNeedles|() { discard Utf8.indexOfAny(empty, byteNeedles, 1) })
        let emptyAnyRuneStart      = Swag.catchPanic(func|empty, runeNeedles|() { discard Utf8.indexOfAny(empty, runeNeedles, 1) })
        Swag.require(emptyStringStart.raised)
        Swag.require(emptyRuneStart.raised)
        Swag.require(emptyNonAsciiRuneStart.raised)
        Swag.require(emptyAnyByteStart.raised)
        Swag.require(emptyAnyRuneStart.raised)

        let stringStart       = Swag.catchPanic(func|text|() { discard Utf8.indexOf(text, "x", text.count + 1) })
        let runeStart         = Swag.catchPanic(func|text|() { discard Utf8.indexOf(text, 'x', text.count + 1) })
        let nonAsciiRuneStart = Swag.catchPanic(func|text|() { discard Utf8.indexOf(text, '\u00E9', text.count + 1) })
        let anyByteStart      = Swag.catchPanic(func|text, byteNeedles|() { discard Utf8.indexOfAny(text, byteNeedles, text.count + 1) })
        let anyRuneStart      = Swag.catchPanic(func|text, runeNeedles|() { discard Utf8.indexOfAny(text, runeNeedles, text.count + 1) })
        Swag.require(stringStart.raised)
        Swag.require(runeStart.raised)
        Swag.require(nonAsciiRuneStart.raised)
        Swag.require(anyByteStart.raised)
        Swag.require(anyRuneStart.raised)
    }
}

#test
{
    let text = "one fish two fish"

    Swag.require(Utf8.contains(text, cast(string, "fish")))
    Swag.require(Utf8.contains(text, 'f'_u8))
    Swag.require(Utf8.contains(text, 'o'_rune))
    Swag.require(not Utf8.contains(text, cast(string, "bird")))

    Swag.require(Utf8.lastIndexOf(text, "fish") == 13)
    Swag.require(Utf8.lastIndexOf(text, "FISH", Utf8.ComparisonType.Latin1NoCase) == 13)
    Swag.require(Utf8.lastIndexOf(text, 'i'_rune) == 14)

    let runeNeedles: [2] rune = ['o'_rune, 't'_rune]
    Swag.require(Utf8.lastIndexOfAny(text, runeNeedles) == 11)
    let missingRuneNeedles: [2] rune = ['z'_rune, '\u2603'_rune]
    Swag.require(Utf8.lastIndexOfAny(text, missingRuneNeedles) == Swag.U64.Max)
    Swag.require(Utf8.lastIndexOfAny(text, runeNeedles[until 0]) == Swag.U64.Max)

    let byteNeedles: [2] u8 = ['h'_u8, 'x'_u8]
    Swag.require(Utf8.lastIndexOfAny(text, byteNeedles) == 16)
    let missingByteNeedles: [2] u8 = ['z'_u8, 'x'_u8]
    Swag.require(Utf8.lastIndexOfAny(text, missingByteNeedles) == Swag.U64.Max)
    Swag.require(Utf8.lastIndexOfAny(text, byteNeedles[until 0]) == Swag.U64.Max)

    Swag.require(Utf8.startsWith(text, "one"))
    Swag.require(Utf8.startsWith(text, "ONE", Utf8.ComparisonType.Latin1NoCase))
    Swag.require(not Utf8.startsWith(text, "fish"))
    Swag.require(Utf8.endsWith(text, "fish"))
    Swag.require(Utf8.endsWith(text, "FISH", Utf8.ComparisonType.Latin1NoCase))
    Swag.require(not Utf8.endsWith(text, "one"))
}

// An empty last-match needle selects the end of a non-empty byte string.
#test
{
    Swag.require(Utf8.lastIndexOf("abc", "") == 3)
    Swag.require(Utf8.lastIndexOf("", "") == Swag.U64.Max)
}

#test
{
    let text = "\u00E9clair\U0001F642"

    Swag.require(Utf8.firstRune(text) == '\u00E9'_rune)
    Swag.require(Utf8.lastRune(text) == '\U0001F642'_rune)
    Swag.require(Utf8.firstRune("") == 0)
    Swag.require(Utf8.lastRune("") == 0)

    Swag.require(Utf8.compare("abc", "abc") == 0)
    Swag.require(Utf8.compare("abc", "abd") == -1)
    Swag.require(Utf8.compare("abd", "abc") == 1)
    Swag.require(Utf8.compare("Ab\u00C9", "ab\u00E9", Utf8.ComparisonType.UnicodeNoCase) == 0)
    Swag.require(Utf8.compare("k", "\u212A", .UnicodeNoCase) == 0)
    Swag.require(Utf8.indexOf("xk", "\u212A", comparisonType: .UnicodeNoCase) == 1)
    Swag.require(Utf8.startsWith("kX", "\u212A", .UnicodeNoCase))
    Swag.require(Utf8.endsWith("xk", "\u212A", .UnicodeNoCase))

    Swag.require(isExactString(Utf8.beautifyName("httpServerURL"), "Http Server URL"))
}

#test
{
    let text = "A\u00E9\U0001F642"
    let expectedRunes:       [3] rune = ['A'_rune, '\u00E9'_rune, '\U0001F642'_rune]
    let expectedByteIndices: [3] u64  = [0, 1, 3]
    var nextCharIndex = 0_u64

    Utf8.visitRunes(text) #code(c, charIndex, byteIndex)
    {
        #assert(#typeof(charIndex) == Utf8.RuneIndex)
        #assert(#typeof(byteIndex) == Utf8.ByteOffset)
        Swag.require(charIndex == cast(Utf8.RuneIndex, nextCharIndex))
        Swag.require(c == expectedRunes[nextCharIndex])
        Swag.require(byteIndex == cast(Utf8.ByteOffset, expectedByteIndices[nextCharIndex]))
        Swag.require(Utf8.byteIndex(text, charIndex).index == byteIndex)
        nextCharIndex += 1
    }

    Swag.require(nextCharIndex == expectedRunes.count)
}

#test
{
    Swag.require(firstNonAsciiRune("ASCII") == 0)
    Swag.require(firstNonAsciiRune("AB\u00E9\U0001F642") == '\u00E9'_rune)
}

// Rune counting crosses packed ASCII blocks without consuming the first byte
// of a following multi-byte rune.
#test
{
    var ascii: [80] u8
    for ref value in ascii
    {
        deref value = 'a'
    }

    for length in 66_u32
    {
        Swag.require(Utf8.countRunes(ascii[until length]) == length)
    }

    Swag.require(Utf8.countRunes("aaaaaaaaaaaaaaa\u00E9") == 16)
    Swag.require(Utf8.countRunes("aaaaaaaaaaaaaaaa\u00E9") == 17)
    Swag.require(Utf8.countRunes("aaaaaaaaaaaaaaaaa\U0001F642") == 18)
}

// Forward and backward ASCII searches preserve exact byte indices across SIMD
// boundaries, arbitrary starts, and scalar tails.
#test
{
    var values: [96] u8
    const ByteNeedles: [4] u8   = ['w', 'x', 'y', 'z']
    const RuneNeedles: [1] rune = ['z']
    for position in 96_u32
    {
        for ref value in values
        {
            deref value = 'a'
        }

        values[position] = 'z'
        let text = cast(string, values[0 to])
        Swag.require(Utf8.indexOfAny(values, ByteNeedles) == position)
        Swag.require(Utf8.indexOfAny(values, RuneNeedles) == position)
        Swag.require(Utf8.lastIndexOfAny(values, ByteNeedles) == position)
        Swag.require(Utf8.lastIndexOfAny(values, RuneNeedles) == position)
        Swag.require(Utf8.indexOfAny(values, ByteNeedles, position + 1) == Swag.U64.Max)
        Swag.require(Utf8.indexOf(text, 'z'_rune) == position)
        Swag.require(Utf8.lastIndexOf(text, 'z'_rune) == position)
    }

    for position in 94_u32
    {
        for ref value in values
        {
            deref value = 'a'
        }

        values[position + 0] = 'x'
        values[position + 1] = 'y'
        values[position + 2] = 'z'
        let text = cast(string, values[0 to])
        Swag.require(Utf8.indexOf(text, "xyz") == position)
        Swag.require(Utf8.lastIndexOf(text, "xyz") == position)
        Swag.require(Utf8.indexOf(text, "XyZ", comparisonType: Utf8.ComparisonType.Latin1NoCase) == position)
        Swag.require(Utf8.lastIndexOf(text, "XyZ", Utf8.ComparisonType.Latin1NoCase) == position)
    }

    for ref value in values
    {
        deref value = 'a'
    }

    let repeated = cast(string, values[0 to])
    Swag.require(Utf8.indexOf(repeated, "azzz") == Swag.U64.Max)
    Swag.require(Utf8.lastIndexOf(repeated, "azzz") == Swag.U64.Max)
    Swag.require(Utf8.indexOf(repeated, "AzZZ", comparisonType: Utf8.ComparisonType.Latin1NoCase) == Swag.U64.Max)
    Swag.require(Utf8.lastIndexOf(repeated, "AzZZ", Utf8.ComparisonType.Latin1NoCase) == Swag.U64.Max)
}

// Byte-index lookup skips only complete ASCII blocks and stops before a
// following multi-byte rune.
#test
{
    var ascii: [80] u8
    for ref value in ascii
    {
        deref value = 'a'
    }

    for index in 81_u32
    {
        let result = Utf8.byteIndex(ascii, cast(Utf8.RuneIndex, index))
        Swag.require(result.index == cast(Utf8.ByteOffset, index))
        Swag.require(result.success == (index < ascii.count))
    }

    let mixed = "aaaaaaaaaaaaaaa\u00E9"
    Swag.require(Utf8.byteIndex(mixed, cast(Utf8.RuneIndex, 15)).index == cast(Utf8.ByteOffset, 15))
    let end = Utf8.byteIndex(mixed, cast(Utf8.RuneIndex, 16))
    Swag.require(end.index == cast(Utf8.ByteOffset, mixed.count) and not end.success)
}

// Latin-1 case folding must not reinterpret another character's continuation bytes.
#test
{
    for prefixSize in 33
    {
        var prefix: String
        for _ in prefixSize
        {
            prefix += "a"
        }

        let first = Format.toString("%\u0100abcdefghijklmnopqrstuvwxyz", prefix.toString())
        let other = Format.toString("%\u0120abcdefghijklmnopqrstuvwxyz", prefix.toString())
        Swag.require(Utf8.compare(first.toString(), other.toString(), .Latin1NoCase) == -1)
        Swag.require(Utf8.compare(other.toString(), first.toString(), .Latin1NoCase) == 1)
        Swag.require(Utf8.compare(first.toString(), first.toString(), .Latin1NoCase) == 0)
        Swag.require(Utf8.indexOf(first.toString(), "\u0120", comparisonType: .Latin1NoCase) == Swag.U64.Max)
        Swag.require(Utf8.lastIndexOf(first.toString(), "\u0120", .Latin1NoCase) == Swag.U64.Max)
    }

    Swag.require(Utf8.compare("\u00C9", "\u00E9", .Latin1NoCase) == 0)
    Swag.require(Utf8.compare("\u0100", "\u0101", .Latin1NoCase) == -1)
    Swag.require(Utf8.compare("\u0100", "\u0101", .UnicodeNoCase) == 0)
    Swag.require(Utf8.compare("\u0080", "\u00A0", .Latin1NoCase) == -1)
    Swag.require(Utf8.compare("\U0001F600", "\U0001F620", .Latin1NoCase) == -1)
    Swag.require(Utf8.compare("\u00E9", "e\u0301", .Latin1NoCase) != 0)
    Swag.require(not Utf8.startsWith("\u0100xyz", "\u0120", .Latin1NoCase))
    Swag.require(not Utf8.endsWith("xyz\u0100", "\u0120", .Latin1NoCase))
}

// A Unicode case pair of another UTF-8 width is found from the end as it is from the start.
#test
{
    const Kelvin = "a\u212Ab\u212Ac"
    Swag.require(Utf8.indexOf(Kelvin, "KB", comparisonType: .UnicodeNoCase) == 1)
    Swag.require(Utf8.lastIndexOf(Kelvin, "K", .UnicodeNoCase) == 5)
    Swag.require(Utf8.lastIndexOf(Kelvin, "kb", .UnicodeNoCase) == 1)
    Swag.require(Utf8.lastIndexOf("k", "\u212A", .UnicodeNoCase) == 0)
    Swag.require(Utf8.lastIndexOf(Kelvin, "d", .UnicodeNoCase) == Swag.U64.Max)
}
