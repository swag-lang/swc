#global #[Swag.StrictSafety]
#global private

using Swag

func scalarCountZeroPositions(bytes: [..] const u8)->struct { even: u64, odd: u64 }
{
    var result: #returntype
    for value, index in bytes where not value
    {
        if index & 1
        {
            result.odd += 1
        }
        else
        {
            result.even += 1
        }
    }

    return result
}

func encodeText(text: string, encoding: Text.Encoding) fail
{
    discard try Text.encode(text, encoding)
}

// A byte-order mark answers on its own, and UTF-32 LE is not read as UTF-16 LE even though it
// opens with the same two bytes.
#test
{
    let utf8:    [4] u8 = [0xEF, 0xBB, 0xBF, 'a']
    let utf16le: [4] u8 = [0xFF, 0xFE, 'a', 0]
    let utf16be: [4] u8 = [0xFE, 0xFF, 0, 'a']
    let utf32le: [8] u8 = [0xFF, 0xFE, 0, 0, 'a', 0, 0, 0]
    let utf32be: [8] u8 = [0, 0, 0xFE, 0xFF, 0, 0, 0, 'a']

    Swag.require(Text.detectEncoding(utf8) == .Utf8)
    Swag.require(Text.detectEncoding(utf16le) == .Utf16Le)
    Swag.require(Text.detectEncoding(utf16be) == .Utf16Be)
    Swag.require(Text.detectEncoding(utf32le) == .Utf32Le)
    Swag.require(Text.detectEncoding(utf32be) == .Utf32Be)

    Swag.require(Text.hasBom(utf16le, .Utf16Le) and not Text.hasBom(utf16le, .Utf16Be))
    Swag.require(Text.bomLength(.Utf8) == 3 and Text.bomLength(.Windows1252) == 0)
    Swag.require(Text.unitSize(.Utf16Be) == 2 and
                 Text.unitSize(.Utf32Le) == 4 and
                 Text.unitSize(.Windows1252) == 1)
}

// Each Unicode encoding round-trips supplementary characters, with BOM output only when requested.
#test
{
    let text = "A€😀"
    let cases: [5] Text.Encoding = [.Utf8, .Utf16Le, .Utf16Be, .Utf32Le, .Utf32Be]
    for encoding in cases
    {
        let bytes  = expect Text.encode(text, encoding, includeBom: true)
        let length = Text.bomLength(encoding)
        Swag.require(Text.hasBom(bytes.toSlice(), encoding))
        Swag.require(Text.decode(bytes.toSlice()[length until bytes.count], encoding) == text)

        let withoutBom = expect Text.encode(text, encoding)
        Swag.require(not Text.hasBom(withoutBom.toSlice(), encoding))
        Swag.require(Text.decode(withoutBom.toSlice(), encoding) == text)
    }
}

// Long ASCII runs and mixed Unicode tails use the expected wire bytes in both byte orders.
#test
{
    func check(encoding: Text.Encoding, asciiIndex: u64, bom, tail: [..] const u8)
    {
        const Ascii  = "_jTs43PlmM~OfYhKZ0-tJczI7qUXGdWbVHQN9A8DgyvBF6pSnCxa.1oREriukwe2L5"
        const Ending = "\x00\u20AC\U0001F642!"

        let empty   = expect Text.encode("", encoding)
        let onlyBom = expect Text.encode("", encoding, includeBom: true)
        Swag.require(empty.isEmpty())
        Swag.require(Slice.equals(onlyBom.toSlice(), bom))

        // The leading NUL in Ending puts the first multibyte rune at offsets 32 through 47.
        for prefixSize in [0_u64, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 65]
        {
            let prefix  = Ascii[until prefixSize]
            let storage = String.join("?", prefix, Ending)

            // Drop the sentinel so encoding starts at an unaligned address.
            let text = storage.toString()[1 until storage.count]

            var expected: Array!{u8}
            var unit:     [4] u8
            for value in cast([..] const u8, prefix)
            {
                unit[asciiIndex] = value
                expected.add(unit[until bom.count])
            }

            expected.add(tail)
            for includeBom in [false, true]
            {
                let encoded      = expect Text.encode(text, encoding, includeBom: includeBom)
                let payloadStart = includeBom ? bom.count : 0
                Swag.require(encoded.count == payloadStart + expected.count)
                let bytes = encoded.toSlice()
                if includeBom
                {
                    Swag.require(Slice.equals(bytes[until payloadStart], bom))
                }

                let payload = bytes[payloadStart until bytes.count]
                Swag.require(Slice.equals(payload, expected.toSlice()))
                let decoded = Text.decode(payload, encoding)
                Swag.require(Slice.equals(decoded.toSlice(), cast([..] const u8, text)))
            }
        }
    }

    check(.Utf16Le, 0, [0xFF_u8, 0xFE], [0_u8, 0, 0xAC, 0x20, 0x3D, 0xD8, 0x42, 0xDE, 0x21, 0])
    check(.Utf16Be, 1, [0xFE_u8, 0xFF], [0_u8, 0, 0x20, 0xAC, 0xD8, 0x3D, 0xDE, 0x42, 0, 0x21])
    check(.Utf32Le, 0, [0xFF_u8, 0xFE, 0, 0], [0_u8, 0, 0, 0, 0xAC, 0x20, 0, 0, 0x42, 0xF6, 1, 0, 0x21, 0, 0, 0])
    check(.Utf32Be, 3, [0_u8, 0, 0xFE, 0xFF], [0_u8, 0, 0, 0, 0, 0, 0x20, 0xAC, 0, 1, 0xF6, 0x42, 0, 0, 0, 0x21])
}

// Homogeneous multibyte runs keep their lane order through width changes and a scalar tail.
#test
{
    struct Run
    {
        text:         string
        utf16, utf32: [..] const u32
        repeat:       u64
    }

    const Ascii        = "a9 "
    const Two          = "\u0080\u00A2\u07FF"
    const Three        = "\u0800\u20AC\uD7FF\uE000"
    const Four         = "\U00010000\U0001F642\U0010FFFF"
    const Tail         = "!\x00\u07FF\u0800\U00010000"
    const AsciiUnits   = [0x61_u32, 0x39, 0x20]
    const TwoUnits     = [0x80_u32, 0xA2, 0x7FF]
    const ThreeUnits   = [0x800_u32, 0x20AC, 0xD7FF, 0xE000]
    const FourUnits    = [0xD800_u32, 0xDC00, 0xD83D, 0xDE42, 0xDBFF, 0xDFFF]
    const FourScalars  = [0x10000_u32, 0x1F642, 0x10FFFF]
    const TailUnits    = [0x21_u32, 0, 0x7FF, 0x800, 0xD800, 0xDC00]
    const TailScalars  = [0x21_u32, 0, 0x7FF, 0x800, 0x10000]
    const TwoRepeats   = 11_u64
    const ThreeRepeats = 6_u64
    let runs = [Run{Ascii, AsciiUnits, AsciiUnits, 1},
                Run{Two, TwoUnits, TwoUnits, TwoRepeats},
                Run{Three, ThreeUnits, ThreeUnits, ThreeRepeats},
                Run{Four, FourUnits, FourScalars, 7},
                Run{Tail, TailUnits, TailScalars, 1}]

    var storage: String = "?"
    var utf16Units, utf32Units: Array!{u32}
    for run in runs
    {
        for _ in run.repeat
        {
            storage.append(run.text)
            utf16Units.add(run.utf16)
            utf32Units.add(run.utf32)
        }
    }

    // Drop the sentinel so the homogeneous runs start from an unaligned base address.
    let text = storage.toString()[1 until storage.count]

    func requireInvalid(text: string, encoding: Text.Encoding)
    {
        requireError(try encodeText(text, encoding), Errors.InvalidFormatError)
    }

    struct Corruption
    {
        offset: u64
        byte:   u8
    }

    // Preserve each continuation position while making a value overlong, surrogate or out of range.
    let threeStart  = Ascii.count + TwoRepeats * Two.count
    let fourStart   = threeStart + ThreeRepeats * Three.count
    let corruptions = [Corruption{Ascii.count + 7 * Two.count, 0xC0},
                       Corruption{threeStart + 3 * Three.count + 2 * 3 + 1, 0xA0},
                       Corruption{fourStart + 3 * Four.count + 2 * 4 + 1, 0x90}]
    var malformed: String = text
    for encoding in [Text.Encoding.Utf16Le, .Utf16Be, .Utf32Le, .Utf32Be]
    {
        let utf32     = encoding == .Utf32Le or encoding == .Utf32Be
        let bigEndian = encoding == .Utf16Be or encoding == .Utf32Be
        let unitSize  = utf32 ? 4_u64 : 2
        let units     = utf32 ? utf32Units.toSlice() : utf16Units.toSlice()
        var expected: Array!{u8}
        for value in units
        {
            for index in unitSize
            {
                let shift = 8 * (bigEndian ? unitSize - index - 1 : index)
                expected.add(cast(u8, (value >> shift) & 0xFF))
            }
        }

        let encoded = expect Text.encode(text, encoding)
        Swag.require(Slice.equals(encoded.toSlice(), expected.toSlice()))

        for corruption in corruptions
        {
            let original = malformed[corruption.offset]
            malformed[corruption.offset] = corruption.byte
            requireInvalid(malformed, encoding)
            malformed[corruption.offset] = original
        }

        requireInvalid(text[until text.count - 1], encoding)
    }
}

// Windows-1252 maps its punctuation extensions and has no BOM.
#test
{
    let bytes = expect Text.encode("café €", .Windows1252, includeBom: true)
    let expected: [6] u8 = ['c', 'a', 'f', 0xE9, ' ', 0x80]
    Swag.require(bytes.count == 6)
    for index in bytes.count
    {
        Swag.require(bytes[index] == expected[index])
    }

    Swag.require(not Text.hasBom(bytes.toSlice(), .Windows1252))
    Swag.require(Text.decode(bytes.toSlice(), .Windows1252) == "café €")
}

// Windows-1252 encodes ASCII, Latin-1 and extension runs at either input alignment.
#test
{
    const Ascii          = "\x000123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_.~"
    const Latin          = "\u00A0\u00BF\u00C0\u00DF\u00E0\u00E9\u00FE\u00FF"
    const Extensions     = "\u20AC\u0161\u2122\u0153\u201C\u0178\u0081\u008D\u008F\u0090\u009D"
    const LatinBytes     = [0xA0_u8, 0xBF, 0xC0, 0xDF, 0xE0, 0xE9, 0xFE, 0xFF]
    const ExtensionBytes = [0x80_u8, 0x9A, 0x99, 0x9C, 0x93, 0x9F, 0x81, 0x8D, 0x8F, 0x90, 0x9D]
    let latin   = String.join(Latin, Latin, Latin, Latin)
    var backing: [192] u8
    let aligned = (32 - (cast(u64, ref backing[0]) & 31)) & 31
    for prefixSize in [0_u64, 15, 16, 17, 31, 32, 33, 65]
    {
        let prefix = Ascii[until prefixSize]
        let text   = String.join(prefix, latin, Extensions)
        var expected: Array!{u8}
        expected.add(cast([..] const u8, prefix))
        for _ in 4
        {
            expected.add(LatinBytes)
        }

        expected.add(ExtensionBytes)
        for offset in [aligned, aligned + 1]
        {
            let window = backing[offset until offset + text.count]
            Slice.copy(window, text.toSlice())
            let encoded = expect Text.encode(cast(string, window), .Windows1252, includeBom: true)
            Swag.require(Slice.equals(encoded.toSlice(), expected.toSlice()))
        }
    }

    // U+008C and the euro share a slot; the three other values share the dagger's slot.
    for unsupported in ["\u008C", "\u0101", "\u0808", "\U00010000"]
    {
        let text = String.join(Ascii, latin, unsupported, Extensions)
        requireError(try encodeText(text, .Windows1252), Errors.InvalidFormatError)
    }
}

// Encoding rejects malformed UTF-8 and runes that the selected single-byte page cannot represent.
#test
{
    let invalidBytes: [2] u8 = [0xC0, 0x80]
    requireError(try encodeText(cast(string, invalidBytes[0 to]), .Utf8), Errors.InvalidFormatError)

    requireError(try encodeText("😀", .Windows1252), Errors.InvalidFormatError)
}

// Compare the vector mask split with the original scalar definition for every tail and for
// arbitrary zero positions on both parities.
#test
{
    var bytes: [80] u8
    for index in bytes.count
    {
        bytes[index] = ((index * 13 + 5) % 11) ? cast(u8, (index + 1)) : 0
    }

    for idx in 80
    {
        let slice    = bytes[until idx]
        let actual   = Text.countZeroPositions(slice)
        let expected = scalarCountZeroPositions(slice)
        Swag.require(actual.even == expected.even)
        Swag.require(actual.odd == expected.odd)
    }
}

// Without a mark the content decides: ASCII stays UTF-8, the zero-byte pattern of Latin text in
// UTF-16 names its byte order, and a byte sequence that is none of those is a single-byte page.
#test
{
    Swag.require(Text.detectEncoding(cast([..] const u8, "plain ascii line\n")) == .Utf8)
    Swag.require(Text.detectEncoding([0x66_u8, 0x6F, 0x00, 0x6F]) == .Windows1252)
    Swag.require(Text.detectEncoding(cast([..] const u8, "café naïve\n")) == .Utf8)

    let le: [12] u8 = ['H', 0, 'e', 0, 'l', 0, 'l', 0, 'o', 0, '!', 0]
    let be: [12] u8 = [0, 'H', 0, 'e', 0, 'l', 0, 'l', 0, 'o', 0, '!']
    Swag.require(Text.detectEncoding(le) == .Utf16Le)
    Swag.require(Text.detectEncoding(be) == .Utf16Be)

    // 0xE9 alone is not valid UTF-8 and carries no zero pattern: code page 1252 accepts it.
    let cp1252: [7] u8 = ['c', 'a', 'f', 0xE9, '\n', 'o', 'k']
    Swag.require(Text.detectEncoding(cp1252) == .Windows1252)
}

// A probe is a prefix, so a multi-byte sequence cut by its end must not demote a UTF-8 file.
#test
{
    let full = cast([..] const u8, "aaaaé")
    Swag.require(Text.detectEncoding(full[0 until full.count - 1]) == .Utf8)

    let fourByte = cast([..] const u8, "aaaa😀")
    Swag.require(Text.detectEncoding(fourByte[0 until fourByte.count - 1]) == .Utf8)

    let invalidTail: [4] u8 = ['c', 'a', 'f', 0xFF]
    Swag.require(Text.detectEncoding(invalidTail) == .Windows1252)

    let brokenTail: [5] u8 = ['c', 'a', 'f', 0xE2, '(']
    Swag.require(Text.detectEncoding(brokenTail) == .Windows1252)
}

// Decoding produces the same UTF-8 whatever the source spells it in, including above the BMP.
#test
{
    let le:  [12] u8 = ['H', 0, 'e', 0, 'l', 0, 'l', 0, 'o', 0, '!', 0]
    let be:  [12] u8 = [0, 'H', 0, 'e', 0, 'l', 0, 'l', 0, 'o', 0, '!']
    let l32: [8] u8  = ['H', 0, 0, 0, 'i', 0, 0, 0]
    let b32: [8] u8  = [0, 0, 0, 'H', 0, 0, 0, 'i']

    Swag.require(Text.decode(le, .Utf16Le) == "Hello!")
    Swag.require(Text.decode(be, .Utf16Be) == "Hello!")
    Swag.require(Text.decode(l32, .Utf32Le) == "Hi")
    Swag.require(Text.decode(b32, .Utf32Be) == "Hi")

    // U+1F600, as a surrogate pair in both orders.
    let emojiLe: [4] u8 = [0x3D, 0xD8, 0x00, 0xDE]
    let emojiBe: [4] u8 = [0xD8, 0x3D, 0xDE, 0x00]
    Swag.require(Text.decode(emojiLe, .Utf16Le) == "\U0001F600")
    Swag.require(Text.decode(emojiBe, .Utf16Be) == "\U0001F600")

    // A lone surrogate is the file's error and becomes the replacement character.
    let lone: [2] u8 = [0x3D, 0xD8]
    Swag.require(Text.decode(lone, .Utf16Le) == "�")

    // Invalid UTF-8 bytes are replaced instead of copied into the returned string.
    let invalidUtf8: [3] u8 = [0x61, 0xFF, 0x62]
    Swag.require(Text.decode(invalidUtf8, .Utf8) == "a�b")
}

// A malformed complete unit and an incomplete final unit each become a replacement character.
#test
{
    func checkPartial(bytes: [..] const u8, encoding: Text.Encoding)
    {
        let complete = Text.unitSize(encoding) * 3
        for length in complete + 1 until bytes.count + 1
        {
            Swag.check(Text.decode(bytes[until length], encoding) == "\uFEFFA\uFFFD\uFFFD", "BOM, complete invalid unit, and partial unit")
            Swag.check(Text.decode(bytes[complete until length], encoding) == "\uFFFD", "partial unit alone")
        }
    }

    // BOM, ASCII A, an isolated low surrogate or a code point above U+10FFFF, and dangling bytes.
    const Le16: [7] u8  = [0xFF, 0xFE, 'A', 0, 0, 0xDC, 0xA5]
    const Be16: [7] u8  = [0xFE, 0xFF, 0, 'A', 0xDC, 0, 0xA5]
    const Le32: [15] u8 = [0xFF, 0xFE, 0, 0, 'A', 0, 0, 0, 0, 0, 0x11, 0, 0xA5, 0xBB, 0xCC]
    const Be32: [15] u8 = [0, 0, 0xFE, 0xFF, 0, 0, 0, 'A', 0, 0x11, 0, 0, 0xA5, 0xBB, 0xCC]
    checkPartial(Le16, .Utf16Le)
    checkPartial(Be16, .Utf16Be)
    checkPartial(Le32, .Utf32Le)
    checkPartial(Be32, .Utf32Be)
}

// UTF-8 recovery emits one replacement for each malformed byte across scanning boundaries.
#test
{
    func appendInvalid(source, expected: *Array!{u8}, bytes: [..] const u8)
    {
        const Replacement: [3] u8 = [0xEF, 0xBF, 0xBD]
        source.add(bytes)
        for _ in bytes.count
        {
            expected.add(Replacement)
        }
    }

    const Acute:      [2] u8 = [0xC3, 0xA9]
    const Astral:     [4] u8 = [0xF0, 0x9F, 0x98, 0x80]
    const Restricted: [3] u8 = [0xE0, 0x9F, 0xBF]
    var tail:     Array!{u8}
    var expected: Array!{u8}
    var run:      [19] u8
    tail.add(Acute)
    expected.add(Acute)
    Slice.fill(run[0 to], 0xFF)
    appendInvalid(ref tail, ref expected, run)
    tail.add(Astral)
    expected.add(Astral)
    Slice.fill(run[0 to], 0x80)
    appendInvalid(ref tail, ref expected, run)
    tail.add(Acute)
    expected.add(Acute)
    appendInvalid(ref tail, ref expected, Restricted)
    tail.add('z'_u8)
    expected.add('z'_u8)
    appendInvalid(ref tail, ref expected, Astral[until 3])

    var ascii: [129] u8
    for ref byte, index in ascii
    {
        deref byte = cast(u8, ('a'_u64 + index % 26))
    }

    for prefixSize in [31_u64, 32, 33, 127, 128, 129]
    {
        let prefix = ascii[until prefixSize]
        var wire: Array!{u8}
        wire.add(prefix)
        wire.add(tail.toSlice())

        // The last continuation byte is present in storage beyond the input slice.
        wire.add(Astral[3])
        let decoded = Text.decode(wire.toSlice()[until wire.count - 1], .Utf8)
        let bytes   = decoded.toSlice()
        Swag.require(bytes.count == prefixSize + expected.count)
        Swag.require(Slice.equals(bytes[until prefixSize], prefix))
        Swag.require(Slice.equals(bytes[prefixSize to], expected.toSlice()))
        #[Swag.Trusted("The capacity is above the length in this expression, so the byte that follows the text is allocated")]
        {
            Swag.require(decoded.capacity > decoded.length and decoded.storage()[decoded.length] == 0)
        }
    }

    var invalid: [65] u8
    for ref byte, index in invalid
    {
        deref byte = index % 2 ? 0x80 : 0xFF
    }

    // Keep at least one full vector after each restart, including at the first scan boundary.
    let trailing = ascii[until 32]
    for count in [7_u64, 8, 9, 23, 24, 25, 63, 64, 65]
    {
        var wire, wanted: Array!{u8}
        appendInvalid(ref wire, ref wanted, invalid[until count])
        let replacementBytes = wanted.count
        let terminal         = Text.decode(wire.toSlice(), .Utf8)
        Swag.require(Slice.equals(terminal.toSlice(), wanted.toSlice()))
        #[Swag.Trusted("The capacity is above the length in this expression, so the byte that follows the text is allocated")]
        {
            Swag.require(terminal.capacity > terminal.length and terminal.storage()[terminal.length] == 0)
        }

        for restart in ["Z", "\u00E9", "\u20AC", "\U0001F600"]
        {
            let valid = cast([..] const u8, restart)
            wire.resize(count)
            wanted.resize(replacementBytes)
            wire.add(valid)
            wanted.add(valid)
            wire.add(trailing)
            wanted.add(trailing)
            let decoded = Text.decode(wire.toSlice(), .Utf8)
            Swag.require(Slice.equals(decoded.toSlice(), wanted.toSlice()))
        }
    }
}

// Endian conversion processes complete vectors and scalar tails identically for UTF-16 and
// UTF-32, including two-byte BMP characters, surrogate pairs and invalid runes.
#test
{
    var utf16: [24] u16
    var le16:  [48] u8
    var be16:  [48] u8
    for index in utf16.count
    {
        let value = cast(u16, (0x80 + index * 53 % 0x780))
        utf16[index]        = value
        le16[2 * index]     = cast(u8, (value & 0xFF))
        le16[2 * index + 1] = cast(u8, (value >> 8))
        be16[2 * index]     = cast(u8, (value >> 8))
        be16[2 * index + 1] = cast(u8, (value & 0xFF))
    }

    for count in utf16.count + 1
    {
        let expected = Utf8.fromUtf16(utf16[until count])
        Swag.require(Text.decode(le16[until 2 * count], .Utf16Le) == expected)
        Swag.require(Text.decode(be16[until 2 * count], .Utf16Be) == expected)
    }

    let utf32: [9] rune = ['A'_rune, 0x80, 0x7FF, 0x800, 0x20AC, 0xD800, 0x10000, 0x10FFFF, 0x110000]
    var le32:  [4 * utf32.count] u8
    var be32:  [4 * utf32.count] u8
    for value, index in utf32
    {
        let bits = cast(u32, value)
        le32[4 * index]     = cast(u8, (bits & 0xFF))
        le32[4 * index + 1] = cast(u8, ((bits >> 8) & 0xFF))
        le32[4 * index + 2] = cast(u8, ((bits >> 16) & 0xFF))
        le32[4 * index + 3] = cast(u8, (bits >> 24))
        be32[4 * index]     = cast(u8, (bits >> 24))
        be32[4 * index + 1] = cast(u8, ((bits >> 16) & 0xFF))
        be32[4 * index + 2] = cast(u8, ((bits >> 8) & 0xFF))
        be32[4 * index + 3] = cast(u8, (bits & 0xFF))
    }

    for count in utf32.count + 1
    {
        let expected = Utf8.fromUnicode(utf32[until count])
        Swag.require(Text.decode(le32[until 4 * count], .Utf32Le) == expected)
        Swag.require(Text.decode(be32[until 4 * count], .Utf32Be) == expected)
    }
}

// Big-endian decoding also accepts bytes that start at an unaligned address.
#test
{
    const Utf16: [22] u8 = [
        0, 'A', 0, 'B', 0, 'C', 0, 'D', 0, 'E', 0, 'F', 0, 'G',
        0xD8, 0x3D, 0xDE, 0x00,
        0xD8, 0, 0, 'H']

    const Utf32: [36] u8 = [
        0, 0, 0, 'A', 0, 0, 0, 'B', 0, 0, 0, 'C', 0, 0, 0, 'D',
        0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0x20, 0xAC, 0, 1, 0xF6, 0, 0, 0, 0, 'Z',
        0x80, 0, 0, 0]

    var backing: [Utf32.count + 15] u8
    let base   = cast(u64, ref backing[0])
    let offset = (17 - (base & 15)) & 15
    var bytes  = backing[offset to]
    Swag.require((cast(u64, ref bytes[0]) & 15) == 1)

    // The pair straddles the eighth unit, while the later high surrogate leaves H intact.
    Slice.copy(bytes[0 until Utf16.count], Utf16)
    let utf16 = bytes[until Utf16.count]
    Swag.require(Text.decode(utf16, .Utf16Be) == "ABCDEFG😀�H")
    Swag.require(Text.decode(utf16[until 16], .Utf16Be) == "ABCDEFG�")

    Slice.copy(bytes[0 until Utf32.count], Utf32)
    let utf32 = bytes[until Utf32.count]
    Swag.require(Text.decode(utf32, .Utf32Be) == "ABCD�€😀Z�")
}

// Code page 1252 is Latin-1 plus the punctuation an actual document uses, where Latin-1 leaves
// unused controls.
#test
{
    func checkRoundTrip(bytes: [..] const u8, mapped: [..] const rune)
    {
        let actual   = Text.decode(bytes, .Windows1252)
        let expected = Utf8.fromUnicode(mapped)
        Swag.require(Slice.equals(actual.toSlice(), expected.toSlice()))
        #[Swag.Trusted("The capacity is above the length in this expression, so the byte that follows the text is allocated")]
        {
            Swag.require(actual.capacity > actual.count and actual.storage()[actual.count] == 0)
        }

        let encoded = expect Text.encode(expected, .Windows1252)
        Swag.require(Slice.equals(encoded.toSlice(), bytes))
    }

    let bytes: [5] u8 = ['c', 'a', 'f', 0xE9, 0x85]
    Swag.require(Text.decode(bytes, .Windows1252) == "café…")
    Swag.require(Text.windows1252Rune(0x80) == 0x20AC)
    Swag.require(Text.windows1252Rune(0x93) == 0x201C)
    Swag.require(Text.windows1252Rune(0xE9) == 0x00E9)

    for byte in [0_u8, 0x81, 0x8D, 0x8F, 0x90, 0x9D]
    {
        Swag.require(Text.windows1252Rune(byte) == cast(rune, byte))
    }

    var allBytes: [256] u8
    var mapped:   [256] rune
    for index in allBytes.count
    {
        allBytes[index] = cast(u8, index)
        mapped[index]   = Text.windows1252Rune(allBytes[index])
    }

    checkRoundTrip(allBytes, mapped)
    for start in [0_u64, 0x7F]
    {
        for count in [15_u64, 16, 17]
        {
            checkRoundTrip(allBytes[start until start + count], mapped[start until start + count])
        }
    }
}

// Every byte means something under code page 1252, so accepting a file cannot be left to the
// decoder: a null character or a crowd of controls is what says binary.
#test
{
    Swag.require(Text.looksLikeText(cast([..] const u8, "a line\tand\r\nanother\n"), .Utf8))

    let invalidUtf8: [8] u8 = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
    Swag.require(not Text.looksLikeText(invalidUtf8, .Utf8))

    // A file-prefix probe may stop in the final multi-byte character.
    let partialUtf8: [3] u8 = ['a', 0xE2, 0x82]
    Swag.require(Text.looksLikeText(partialUtf8, .Utf8))

    let withNul: [4] u8 = ['a', 0, 'b', 'c']
    Swag.require(not Text.looksLikeText(withNul, .Windows1252))

    let controls: [8] u8 = [1, 2, 3, 4, 5, 6, 7, 'a']
    Swag.require(not Text.looksLikeText(controls, .Windows1252))

    // The same zero bytes are ordinary content once they are read as UTF-16.
    let le: [12] u8 = ['H', 0, 'e', 0, 'l', 0, 'l', 0, 'o', 0, '!', 0]
    Swag.require(Text.looksLikeText(le, .Utf16Le))
}

// The text heuristic permits form feed and accepts exactly one other control per twenty runes.
#test
{
    Swag.require(Text.looksLikeText(cast([..] const u8, "page one\fpage two"), .Utf8))

    var atLimit:   [20] u8
    var overLimit: [19] u8
    for index in atLimit.count
    {
        atLimit[index] = 'a'
    }

    for index in overLimit.count
    {
        overLimit[index] = 'a'
    }

    atLimit[0]   = 1
    overLimit[0] = 1

    Swag.require(Text.looksLikeText(atLimit, .Utf8))
    Swag.require(not Text.looksLikeText(overLimit, .Utf8))
}

// A streamed segment never splits a character, and the position advances by the bytes consumed
// rather than by the length of the UTF-8 it returned.
#test
{
    let tempDirectory = Env.getSpecialDirectory(.Temp)
    let fileName      = Path.combine(tempDirectory.toString(), Format.toString("core_textchunk_%.bin", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    // "Hello!" repeated, in UTF-16 LE, with one emoji whose surrogate pair straddles a boundary.
    var bytes: Array!{u8}
    for _ in 5
    {
        for c in "Hello!"
        {
            bytes.add(cast(u8, c))
            bytes.add(0)
        }
    }

    bytes.add(0x3D)
    bytes.add(0xD8)
    bytes.add(0x00)
    bytes.add(0xDE)
    discard expect File.writeAllBytes(fileName, bytes.toSlice())

    var stream = expect File.openRead(fileName)

    var text: String
    var reads = 0_u32
    for _ in 64
    {
        let chunk = expect stream.readTextChunk(10, .Utf16Le)
        if chunk.isEmpty()
        {
            break
        }

        text  += chunk
        reads += 1
    }

    Swag.require(reads > 1)
    Swag.require(text == "Hello!Hello!Hello!Hello!Hello!\U0001F600")
    Swag.require(expect stream.position() == bytes.count)
}
