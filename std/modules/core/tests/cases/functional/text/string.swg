#global private

using Swag

func assertConstStringByteBorrows(value: *const String)->u64
{
    var count = 0_u64
    for ref byte, index in deref value
    {
        #assert(#typeof(byte) == *const u8)
        Swag.require(deref byte == (deref value)[index])
        count += 1
    }

    return count
}

func makePatternString(count: u64)->String
{
    var result: #returntype
    for i in count
    {
        let offset = cast(u8, (i % 26))
        result.append('a'_u8 + offset)
    }

    return result
}

func reverseIndexOfByteAtLeast(value: String, minByte: u8)->u64
{
    for byte, index in value.reversed() where byte >= minByte
    {
        return index
    }

    return Swag.U64.Max
}

#test
{
    let owned:  String = "middle"
    let equal:  string = "middle"
    let before: string = "before"
    let after:  string = "zebra"

    Swag.require(equal == owned)
    Swag.require(not (equal != owned))
    Swag.require(before != owned)
    Swag.require(before < owned)
    Swag.require(before <= owned)
    Swag.require(equal <= owned)
    Swag.require(after > owned)
    Swag.require(after >= owned)
    Swag.require(equal >= owned)
    Swag.require((before <=> owned) < 0)
    Swag.require((equal <=> owned) == 0)
    Swag.require((after <=> owned) > 0)
}

#test
{
    let text = String.from("A\u00E9\U0001F642")
    let expectedRunes:       [3] rune = ['A'_rune, '\u00E9'_rune, '\U0001F642'_rune]
    let expectedByteIndices: [3] u64  = [0, 1, 3]

    var nextCharIndex = 0_u64
    for value, charIndex, byteIndex in text.runes()
    {
        #assert(#typeof(charIndex) == Utf8.RuneIndex)
        #assert(#typeof(byteIndex) == Utf8.ByteOffset)
        Swag.require(charIndex == cast(Utf8.RuneIndex, nextCharIndex))
        Swag.require(value == expectedRunes[nextCharIndex])
        Swag.require(byteIndex == cast(Utf8.ByteOffset, expectedByteIndices[nextCharIndex]))
        nextCharIndex += 1
    }

    Swag.require(nextCharIndex == expectedRunes.count)

    var empty: String
    var emptyCount = 0_u64
    for value, charIndex, byteIndex in empty.runes()
    {
        Swag.require(value == 0 and charIndex == cast(Utf8.RuneIndex, emptyCount) and byteIndex == cast(Utf8.ByteOffset, 0))
        emptyCount += 1
    }

    Swag.require(emptyCount == 0)
}

#test
{
    var value: String
    Swag.require(value.isNull())
    Swag.require(value.isEmpty())
    Swag.require(value.isNullOrEmpty())
    Swag.require(value.back() == 0)
    Swag.require(isExactString(value, ""))

    value.ensureNotNull()
    Swag.require(not value.isNull())
    Swag.require(value.isEmpty())
    Swag.require(value.isNullOrEmpty())
    Swag.require(isExactString(value, ""))

    value = " core "
    Swag.require(not value.isNull())
    Swag.require(not value.isEmpty())
    Swag.require(not value.isNullOrEmpty())
    Swag.require(isExactString(value, " core "))

    value.trim()
    Swag.require(isExactString(value, "core"))

    value.insert(0, "[")
    value.append("]")
    Swag.require(isExactString(value, "[core]"))

    value.remove(0)
    value.removeBack()
    Swag.require(isExactString(value, "core"))

    value.clear()
    Swag.require(value.isEmpty())
    Swag.require(value.isNullOrEmpty())
    Swag.require(isExactString(value, ""))
    let emptyCstr = cast(maybe cstring, value)
    Swag.require(emptyCstr.count == 0)

    value = "abc"
    Swag.require(isExactString(value, "abc"))
    let cstr = cast(maybe cstring, value)
    Swag.require(cstr.count == 3)

    let nullText: maybe string = null
    value = nullText
    Swag.require(value.isEmpty())
    Swag.require(isExactString(value, ""))
    let nullCstr = cast(maybe cstring, value)
    Swag.require(nullCstr.count == 0)
}

#test
{
    var value: String = "abcdef"
    Swag.require(isExactString(value, "abcdef"))

    Swag.require(value[0] == 'a'_u8)
    Swag.require(value.back() == 'f'_u8)
    Swag.require(value[1 to 3] == "bcd")
    Swag.require(not (value == value[0 to 2]))
    Swag.require(value == value[0 to 5])
    Swag.require(value < "abcdeg")
    Swag.require(value > "abcdee")
    Swag.require((value <=> "abcdef") == 0)

    value[1] = 'Z'_u8
    value[2] += 1_u8
    value[2] -= 1_u8
    let expectedText: string = "aZcdef"
    Swag.require(isExactString(value, expectedText))

    var visitedCount = 0_u64
    for byte, index in value
    {
        Swag.require(index < expectedText.count)
        Swag.require(byte == expectedText[index])
        visitedCount += 1
    }

    Swag.require(visitedCount == expectedText.count)
    Swag.require(assertConstStringByteBorrows(ref value) == expectedText.count)

    for ref byte in value
    {
        deref byte += 1_u8
    }

    Swag.require(isExactString(value, "b[defg"))

    Swag.require(reverseIndexOfByteAtLeast(value, 'd'_u8) == 5)
}

#test
{
    var value: String
    value.append('A'_u8)
    value.append('B'_rune)
    value.append("\u00E9")
    Swag.require(isExactString(value, "AB\u00E9"))

    value += "!"
    value += '?'_rune
    value += '#'_u8
    Swag.require(isExactString(value, "AB\u00E9!?#"))

    let strings: [3] string = ["-", "xy", "-"]
    value += strings
    Swag.require(isExactString(value, "AB\u00E9!?#-xy-"))

    let runes: [2] rune = ['\u00E9'_rune, '!'_rune]
    value += runes
    Swag.require(isExactString(value, "AB\u00E9!?#-xy-\u00E9!"))

    let bytes: [3] u8 = ['1'_u8, '2'_u8, '3'_u8]
    value += bytes
    Swag.require(isExactString(value, "AB\u00E9!?#-xy-\u00E9!123"))

    value.appendFormat(":%/%/%%", "left", "right")
    Swag.require(isExactString(value, "AB\u00E9!?#-xy-\u00E9!123:left/right/%"))
}

// Appending a byte at an odd offset must keep the text and its terminator valid.
#test
{
    var value: String
    value.append('a'_u8)
    value.append('b'_u8)

    Swag.require(value == "ab")
    Swag.require(value.length == 2)
    Swag.require(value.storage()[value.length] == 0)
}

#test
{
    var value: String = "core"

    value.insert(0, '['_u8)
    value.insert(1, "std:")
    value.insert(value.count, ']'_u8)
    value.insert(value.count, "")
    Swag.require(isExactString(value, "[std:core]"))

    value.insert(5, 0_u8)
    Swag.require(value.length == 11 and value[5] == 0 and value.storage()[value.length] == 0)
    value.remove(5)
    Swag.require(isExactString(value, "[std:core]"))

    value.remove(1, 4)
    Swag.require(isExactString(value, "[core]"))

    value.removeBack(1)
    value.remove(0, 1)
    Swag.require(isExactString(value, "core"))

    value.remove(2, 0)
    value.removeBack(0)
    Swag.require(isExactString(value, "core"))
}

#test
{
    var value: String = "1234"
    let tail = value[1 to 3]
    value = tail
    Swag.require(isExactString(value, "234"))

    value = "1234"
    let middle = value[1 to 2]
    value.insert(0, middle)
    Swag.require(isExactString(value, "231234"))

    value = "1234"
    let repl = value[1 to 2]
    value.replace("1", repl)
    Swag.require(isExactString(value, "23234"))
}

#test
{
    var value: String = "  \tcore\r\n"
    value.trimStart()
    Swag.require(isExactString(value, "core\r\n"))

    value = "  \tcore\r\n"
    value.trimEnd()
    Swag.require(isExactString(value, "  \tcore"))

    value.trim()
    Swag.require(isExactString(value, "core"))

    value = "                \u00A0core\u00A0                "
    value.trimStart()
    Swag.require(isExactString(value, "core\u00A0                "))
    value.trimEnd()
    Swag.require(isExactString(value, "core"))

    value = "one fish, two fish, red fish"
    value.replace("fish", "cat")
    Swag.require(isExactString(value, "one cat, two cat, red cat"))

    value.replace("cat", "bird")
    Swag.require(isExactString(value, "one bird, two bird, red bird"))

    value.replace("bird", "")
    Swag.require(isExactString(value, "one , two , red "))

    value.replace("", "ignored")
    Swag.require(isExactString(value, "one , two , red "))

    var unicodeReplace = String.from("k K \u212A")
    unicodeReplace.replace("\u212A", "x", Utf8.ComparisonType.UnicodeNoCase)
    Swag.require(isExactString(unicodeReplace, "x x x"))

    value = "AaA"
    value.replace("a", "x", Utf8.ComparisonType.Latin1NoCase)
    Swag.require(isExactString(value, "xxx"))

    value = "a,b,,c"
    value.replace(','_rune, "|")
    Swag.require(isExactString(value, "a|b||c"))

    value.replace('|'_rune, "")
    Swag.require(isExactString(value, "abc"))
}

// A null replacement removes all matching text, as documented by String.replace.
#test
{
    var value: String = "one fish, two fish"
    let nullReplacement: maybe string = null
    value.replace("fish", nullReplacement)
    Swag.require(isExactString(value, "one , two "))
}

#test
{
    var value: String = "Core Caf\u00E9"

    Swag.require(value.contains('C'_u8))
    Swag.require(value.contains('\u00E9'_rune))
    Swag.require(value.contains(cast(string, "Caf")))

    let needle: [3] u8 = ['a'_u8, 'f'_u8, 0xC3]
    Swag.require(value.contains(cast([..] const u8, needle)))

    Swag.require(value.startsWith("Core"))
    Swag.require(value.startsWith("core", Utf8.ComparisonType.Latin1NoCase))
    Swag.require(not value.startsWith("Cafe"))

    Swag.require(value.endsWith("Café"))
    Swag.require(not value.endsWith("Core"))
    Swag.require(value.endsWith("café", Utf8.ComparisonType.Latin1NoCase))

    Swag.require(value.indexOf("Core") == 0)
    Swag.require(value.indexOf("Caf") == 5)
    Swag.require(value.indexOf("core", comparisonType: Utf8.ComparisonType.Latin1NoCase) == 0)
    Swag.require(value.indexOf("missing") == Swag.U64.Max)
    Swag.require(value.indexOf('\u00E9'_rune) == 8)
    Swag.require(value.indexOf('\u00E9'_rune, 10) == Swag.U64.Max)

    let runes = value.toRuneArray()
    Swag.require(runes.count == 9)
    Swag.require(runes[0] == 'C'_rune)
    Swag.require(runes[8] == '\u00E9'_rune)
}

// Empty needles have the documented string and byte-slice containment behavior.
#test
{
    let value = String.from("abc")
    var empty: String

    Swag.require(not value.contains(""))
    Swag.require(value.contains(cast([..] const u8, "")))
    Swag.require(value.indexOf("") == Swag.U64.Max)
    Swag.require(value.startsWith(""))
    Swag.require(value.endsWith(""))
    Swag.require(not empty.startsWith(""))
    Swag.require(not empty.endsWith(""))
}

// String search methods keep the same bounds contract as their UTF-8 implementations.
#test
{
    var empty: String
    var text = String.from("x")

    Swag.require(empty.indexOf("x", 0) == Swag.U64.Max)
    Swag.require(empty.indexOf('x', 0) == Swag.U64.Max)
    Swag.require(empty.indexOf("x", empty.count) == Swag.U64.Max)
    Swag.require(empty.indexOf('x', empty.count) == Swag.U64.Max)
    Swag.require(text.indexOf("x", text.count) == Swag.U64.Max)
    Swag.require(text.indexOf('x', text.count) == Swag.U64.Max)

    #static if #safety(Swag.SafetyWhat.BoundCheck)
    {
        let emptyStringStart = Swag.catchPanic(func|ref empty|() { discard empty.indexOf("x", 1) })
        let emptyRuneStart   = Swag.catchPanic(func|ref empty|() { discard empty.indexOf('x', 1) })
        let stringStart      = Swag.catchPanic(func|ref text|() { discard text.indexOf("x", text.count + 1) })
        let runeStart        = Swag.catchPanic(func|ref text|() { discard text.indexOf('x', text.count + 1) })
        Swag.require(emptyStringStart.raised and emptyRuneStart.raised)
        Swag.require(stringStart.raised and runeStart.raised)
    }
}

#test
{
    var value: String = "alpha"
    let ptr = cast(*const String, ref value)

    Swag.require(ptr.toString() == "alpha")
    Swag.require(deref ptr == "alpha")
}

#test
{
    var value: String = "az\u00E9"
    value.makeUpper()
    Swag.require(isExactString(value, "AZ\u00C9"))

    value.makeLower()
    Swag.require(isExactString(value, "az\u00E9"))

    value = "az\u00E9"
    value.makeUpper(CharacterSet.Unicode)
    Swag.require(isExactString(value, "AZ\u00C9"))

    value.makeLower(CharacterSet.Unicode)
    Swag.require(isExactString(value, "az\u00E9"))

    Swag.require(isExactString(value.toUpper(), "AZ\u00C9"))
    Swag.require(isExactString(value.toLower(), "az\u00E9"))
    Swag.require(isExactString(String.toUpper("az\u00E9"), "AZ\u00C9"))
    Swag.require(isExactString(String.toLower("AZ\u00C9"), "az\u00E9"))
    Swag.require(isExactString(String.toUpper(null), ""))
    Swag.require(isExactString(String.toLower(null), ""))

    var reserved: String = "az\u00E9"
    reserved.reserve(128)
    let capacity = reserved.capacity
    reserved.makeUpper(CharacterSet.Unicode)
    Swag.require(isExactString(reserved, "AZ\u00C9"))
    Swag.require(reserved.capacity >= capacity)
}

#test
{
    var small:     String = "small"
    var smallCopy: String
    smallCopy = small
    small[0]  = 'S'_u8
    Swag.require(isExactString(small, "Small"))
    Swag.require(isExactString(smallCopy, "small"))

    var movedSmall: String
    movedSmall = #move smallCopy
    Swag.require(isExactString(movedSmall, "small"))

    var big = makePatternString(80)
    var expectedBig: String = big
    Swag.require(big.capacity > StringSmallSize)

    var bigCopy: String
    bigCopy = big
    big[0]  = 'Z'_u8
    Swag.require(big[0] == 'Z'_u8)
    Swag.require(expectedBig[0] == 'a'_u8)
    Swag.require(isExactString(bigCopy, expectedBig.toString()))

    var movedBig: String
    movedBig = #move bigCopy
    Swag.require(isExactString(movedBig, expectedBig.toString()))

    var reserved: String = "reserve"
    reserved.reserve(64)
    Swag.require(reserved.capacity >= 64)
    Swag.require(isExactString(reserved, "reserve"))

    reserved.grow(128)
    Swag.require(reserved.capacity >= 128)
    Swag.require(isExactString(reserved, "reserve"))

    var truncated: String = "reserve"
    truncated.reserve(4)
    Swag.require(isExactString(truncated, "res"))
    Swag.require(truncated.capacity == StringSmallSize)
    Swag.require(truncated.storage()[truncated.length] == 0)

    truncated.reserve(0)
    Swag.require(truncated.isEmpty())
    Swag.require(truncated.storage()[0] == 0)
    Swag.require(cast(maybe cstring, truncated).count == 0)

    var heapTruncated = makePatternString(80)
    heapTruncated.reserve(4)
    Swag.require(isExactString(heapTruncated, "abc"))
    Swag.require(heapTruncated.storage()[3] == 0)

    var heapShrunk = makePatternString(80)
    heapShrunk.reserve(32)
    Swag.require(heapShrunk.length == 31)
    Swag.require(heapShrunk.storage()[heapShrunk.length] == 0)
    Swag.require(cast(maybe cstring, heapShrunk).count == 31)

    var allocatedEmpty: String
    allocatedEmpty.reserve(64)
    Swag.require(allocatedEmpty.isEmpty())
    Swag.require(allocatedEmpty.storage()[0] == 0)
    Swag.require(cast(maybe cstring, allocatedEmpty).count == 0)
}

#test
{
    let fromValue = String.from("from")
    Swag.require(isExactString(fromValue, "from"))

    let fromNull = String.from(null)
    Swag.require(isExactString(fromNull, ""))

    let joined = String.join("a", "b", "c")
    Swag.require(joined == "abc")
    Swag.require(joined.count == 3)
    Swag.require(isExactString(joined, "abc"))

    let joinedWithSeparator = String.joinWith(",", "a", "b", "c")
    Swag.require(isExactString(joinedWithSeparator, "a,b,c"))

    let joinedWithoutSeparator = String.joinWith("", "a", "b", "c")
    Swag.require(isExactString(joinedWithoutSeparator, "abc"))

    var value: String = "123456789"
    Swag.require(Hash.hash32(value) == Hash.hashBytes32(value.toSlice()))
}

#test
{
    var value: String = "caf\u00E9"
    Swag.require(value.contains('\u00E9'_rune))
    Swag.require(value.indexOf('\u00E9'_rune) == 3)
}

// Appending 'String' rvalues must accumulate intact content: the temporary's buffer has
// to stay alive until 'opAssign' consumed the view produced by the implicit cast.
#test
{
    var accumulator: String
    for i in 32
    {
        accumulator += Format.toString("fragment-%-padded-beyond-the-small-string-size;", i)
    }

    // 32 fragments of 46 bytes plus the decimal digits of 0..31.
    Swag.require(accumulator.length == 32 * 46 + 10 + 22 * 2)
    Swag.require(accumulator.startsWith("fragment-0-padded"))
    Swag.require(accumulator.endsWith("fragment-31-padded-beyond-the-small-string-size;"))
}

// A String that holds nothing answers an address for its storage too, on the same terms as
// an empty array: the walk is bounded by 'length', which is zero.
#test
{
    var empty: String
    Swag.require(empty.isNull())
    Swag.require(empty.storage() != null)

    empty = "abc"
    Swag.require(empty.storage()[0] == 'a')
}

// Replacing a rune removes all of its bytes, whatever its encoded length.
#test
{
    var text = String.from("a€b€c")
    text.replace('€', "EUR")
    Swag.require(text == "aEURbEURc")

    var shorter = String.from("x→y→z")
    shorter.replace('→', "")
    Swag.require(shorter == "xyz")
}

// Trimming the start moves the kept text over the space it removes.
#test
{
    var text = String.from("  \t  leading space removed, longer than the inline storage")
    text.trimStart()
    Swag.require(text == "leading space removed, longer than the inline storage")
}

// A Unicode case change keeps the zero terminator a cstring view relies on.
#test
{
    var text = String.from("ÉTÉ")
    text.makeLower(.Unicode)
    Swag.require(text == "été")
    Swag.require(text.storage()[text.length] == 0)

    let runes: [3] rune = ['😀', '😀', '😀']
    let wide = Utf8.fromUnicode(runes)
    Swag.require(wide.length == 12)
    Swag.require(wide.storage()[wide.length] == 0)
}

// Borrowed source bytes survive growth from both inline and allocated storage.
#test
{
    for original in ["abc123abc123abc", "abc123abc123abc123abc"]
    {
        var appended: String = original
        let appendSource     = appended[until 3]
        appended.append(appendSource)
        Swag.require(isExactString(appended, Format.toString("%abc", original)))

        var inserted: String = original
        let insertSource     = inserted[until 3]
        inserted.insert(0, insertSource)
        Swag.require(isExactString(inserted, Format.toString("abc%", original)))
    }
}

// Search and replacement views can each refer to the bytes being changed.
#test
{
    struct AliasCase
    {
        source:         string
        searchReplaced: string
        valueReplaced:  string
    }

    let cases: [2] AliasCase = [
        AliasCase{"abc123abc123abc", "X123X123X", "abcabc23abcabc23abc"},
        AliasCase{"abc123abc123abc123abc", "X123X123X123X", "abcabc23abcabc23abcabc23abc"}]

    for sample in cases
    {
        var search: String = sample.source
        let what = search[until 3]
        search.replace(what, "X")
        Swag.require(isExactString(search, sample.searchReplaced))

        var replacement: String = sample.source
        let by = replacement[until 3]
        replacement.replace('1'_rune, by)
        Swag.require(isExactString(replacement, sample.valueReplaced))
    }
}

// Owned strings retain text equality when nested in composite values.
#test
{
    struct Item { label: String, id: u32 }
    struct Wrapper { item: Item }
    let first = Item{String.from("same text"), 7}
    let equal = Item{String.from("same text"), 7}
    Swag.require(first.label.toSlice().buffer != equal.label.toSlice().buffer)
    Swag.require(first.label == equal.label)
    Swag.require(first == equal)
    Swag.require(Wrapper{first} == Wrapper{equal})
    Swag.require([first] == [equal])
    Swag.require(first != Item{String.from("other text"), 7})
    Swag.require(first != Item{String.from("same text"), 8})
    Swag.require(Item{String{}, 0} == Item{String.from(""), 0})
}

// Content equality of separate buffers across every size class the runtime compares in place
// (1 to 3 bytes, 4 to 7, 8 to 15, 16 to 32) and the memcmp fallback above them. A difference is
// placed at each position, so the head and the tail of an overlapping read are both exercised.
#test
{
    for count in 49
    {
        let left  = makePatternString(count)
        let right = makePatternString(count)
        Swag.require(count == 0 or left.toString().buffer != right.toString().buffer)
        Swag.require(left.toString() == right.toString())
        Swag.require(not (left.toString() != right.toString()))

        for at in count
        {
            let flipped = left[at] ^ 0x20
            var changed: String
            for i in count
            {
                changed.append(i == at ? flipped : left[i])
            }

            Swag.require(left.toString() != changed.toString())
            Swag.require(not (left.toString() == changed.toString()))
        }

        // A shorter prefix is never equal, even when every byte it holds matches.
        if count
        {
            let prefix = makePatternString(count - 1)
            Swag.require(left.toString() != prefix.toString())
        }
    }
}

// Compact adjacent matches, leave lone carriage returns alone and preserve the
// terminator even when the last match reaches the end of the buffer.
#test
{
    var lines = String.from("\r\n\r\ntext\r\r\nend\r\n")
    lines.replace("\r\n", "\n")
    Swag.require(isExactString(lines, "\n\ntext\r\nend\n") and lines.storage()[lines.count] == 0)

    var pairs = String.from("AaAaa!")
    pairs.replace("aa", "a", .Latin1NoCase)
    Swag.require(isExactString(pairs, "aaa!"))
    pairs.replace("a", "a")
    Swag.require(isExactString(pairs, "aaa!"))
    pairs.replace("a", "")
    Swag.require(isExactString(pairs, "!") and pairs.storage()[1] == 0)
}

#test
{
    // Replacing the replacement character leaves an invalid byte alone, and a surrogate matches nothing.
    let source:   [6] u8 = ['a', 0x80, 0xEF, 0xBF, 0xBD, 'c']
    let expected: [4] u8 = ['a', 0x80, '-', 'c']
    var value = String.from(cast(string, source))
    value.replace(0xFFFD_rune, "-")
    Swag.require(value == cast(string, expected))

    value = "a\uFFFDb"
    value.replace(0xD800_rune, "-")
    Swag.require(value == "a\uFFFDb")
}

#test
{
    // A length that is set without a value keeps the text, publishes what was written in the reserve, and ends with a zero.
    var value = String.from("abc")
    value.reserve(100)
    value.storage()[3] = 'd'
    value.resizeUninitialized(4)
    Swag.require(isExactString(value, "abcd") and value.capacity == 100 and value.storage()[4] == 0)
    value.resizeUninitialized(2)
    Swag.require(isExactString(value, "ab") and value.storage()[2] == 0)
    value.resizeUninitialized(100)
    Swag.require(value.count == 100 and
                 value.capacity == 200 and
                 value.toString()[0 until 2] == "ab" and
                 value.storage()[100] == 0)

    var none: String
    none.resizeUninitialized(0)
    Swag.require(none.isEmpty() and none.storage()[0] == 0)
}

#test
{
    // The appended bytes are the last ones, from the inline storage to an allocation, and those that are not used go back.
    var value = String.from("ab")
    let first = value.emplaceSlice(3)
    Swag.require(first.count == 3)
    first[0] = 'c'
    first[1] = 'd'
    first[2] = 'e'
    Swag.require(isExactString(value, "abcde") and value.storage()[5] == 0)
    let second = value.emplaceSlice(StringSmallSize * 2)
    for ref byte in second
    {
        deref byte = 'x'
    }

    Swag.require(value.count == 5 + StringSmallSize * 2 and
                 value.back() == 'x' and
                 value.storage()[value.count] == 0)
    value.truncate(6)
    Swag.require(isExactString(value, "abcdex") and value.storage()[6] == 0)
    value.truncate(6)
    value.truncate(0)
    Swag.require(value.isEmpty() and value.storage()[0] == 0)

    var none: String
    none.truncate(0)
    Swag.require(none.isEmpty() and none.buffer == null)
}

struct SelectedAllocator
{
    allocationCount: u32
    #[Swag.Align(16)]
    storage: [256] u8
}

impl Swag.IAllocator for SelectedAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        .allocationCount += 1
        request.address  = ref .storage[0]
    }

    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

#test
{
    // The storage comes from the selected allocator.
    var probe: SelectedAllocator
    var value: String
    value.setAllocator(probe)
    value.append("a text that is longer than what the string holds inside itself")
    Swag.require(value.startsWith("a text") and
                 value.buffer == cast([*] u8, ref probe.storage[0]) and
                 probe.allocationCount == 1)
}

// '+=' with bytes that the string itself holds: the growth moves them, and the result has the bytes from before.
#test
{
    // Inline, then on the heap, then a growth from the heap to the heap.
    var value = String.from("0123456789")
    for _ in 4
    {
        let before   = String.from(value.toString())
        let expected = String.join(before.toString(), before.toString())
        let bytes: [..] const u8 = value.toSlice()
        value += bytes
        Swag.require(isExactString(value, expected.toString()))
    }

    // A part of the string.
    var part = String.from("abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz")
    let inner: [..] const u8 = part.toSlice()[3 until 6]
    part += inner
    Swag.require(part.toString() == "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzdef")
}

// '+=' with no bytes changes nothing, on a string with and without storage.
#test
{
    let none:  [..] const u8 = []
    var blank: String
    blank += none
    Swag.require(blank.length == 0)
    Swag.require(blank.toString() == "")

    var value = String.from("abc")
    value += none
    value += value.toSlice()[1 until 1]
    Swag.require(value.toString() == "abc")
    Swag.require(value.length == 3)
}

// '+=' with a list of strings that the string itself holds: each one has the text from before.
#test
{
    var value = String.from("0123456789")
    for _ in 4
    {
        let before   = String.from(value.toString())
        let expected = String.join(before.toString(), before.toString(), "-", before.toString()[1 until 4])
        let parts: [3] string = [value.toString(), "-", value.toString()[1 until 4]]
        value += parts
        Swag.require(isExactString(value, expected.toString()))
    }

    // Nothing to add changes nothing.
    let before = String.from(value.toString())
    let blanks: [2] string = ["", ""]
    value += blanks
    Swag.require(isExactString(value, before.toString()))
}

// A replacement that changes the length keeps the text between the matches, and before and after them.
#test
{
    var text: String = "\none\ntwo\n"
    text.replace("\n", "\r\n")
    Swag.require(text == "\r\none\r\ntwo\r\n")
    Swag.require(text.storage()[text.length] == 0)

    text = "straße STRASSE Kelvin K"
    text.replace("k", "kilo", .UnicodeNoCase)
    Swag.require(text == "straße STRASSE kiloelvin kilo")
    text.replace("absent", "a longer text", .UnicodeNoCase)
    Swag.require(text == "straße STRASSE kiloelvin kilo")
    text.replace("kilo", null, .UnicodeNoCase)
    Swag.require(text == "straße STRASSE elvin ")
}

#test
{
    let empty: String = ""
    Swag.require(empty[to] == "")
    Swag.require(empty[until 0] == "")

    let text = String.from("abcd")
    Swag.require(text[text.length to] == "")
    Swag.require(text[2 until 2] == "")
    Swag.require(text[until 2] == "ab")
    Swag.require(text[2 to] == "cd")
}
