#global #[Swag.StrictSafety]
#global private

// A pair straddling the requested segment stays together in either UTF-16 byte order.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_utf16_segment_boundary.tmp")
    defer discard catch File.delete(fileName)

    for encoding in [Text.Encoding.Utf16Le, .Utf16Be]
    {
        var bytes: [8] u8 = ['A', 0, 0x3D, 0xD8, 0x00, 0xDE, 'B', 0]
        if encoding == .Utf16Be
        {
            for index in 4
            {
                swap(ref bytes[index * 2], ref bytes[index * 2 + 1])
            }
        }

        discard expect File.writeAllBytes(fileName, bytes)
        var stream = expect File.openRead(fileName)

        // Five requested bytes are rounded to two complete UTF-16 units.
        let first = expect stream.readTextChunk(5, encoding)
        Swag.require(first == "A")
        Swag.require(expect stream.position() == 2)

        let pair = expect stream.readTextChunk(5, encoding)
        Swag.require(pair == "\U0001F600")
        Swag.require(expect stream.position() == 6)

        let last = expect stream.readTextChunk(5, encoding)
        Swag.require(last == "B")
        Swag.require(expect stream.position() == bytes.count)
        let end = expect stream.readTextChunk(5, encoding)
        Swag.require(end.isEmpty())
    }
}

// Whole-file and segmented reads replace a partial final unit. Only the former skips the BOM.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_truncated_text_unit.tmp")
    defer discard catch File.delete(fileName)

    for encoding in [Text.Encoding.Utf16Le, .Utf16Be, .Utf32Le, .Utf32Be]
    {
        var bytes    = expect Text.encode("A", encoding, includeBom: true)
        let unit     = Text.unitSize(encoding)
        let complete = bytes.count
        for tailLength in 1 until unit
        {
            bytes.resize(complete)
            for _ in tailLength
            {
                bytes.add(0xA5)
            }

            discard expect File.writeAllBytes(fileName, bytes.toSlice())
            let whole = expect File.readAllText(fileName, encoding: encoding)
            Swag.check(whole == "A\uFFFD", "explicit encoding skips the BOM and replaces the final partial unit")

            var stream = expect File.openRead(fileName)
            Swag.require(expect stream.readTextChunk(2 * unit, encoding) == "\uFEFFA")
            Swag.require(expect stream.readTextChunk(4, encoding) == "\uFFFD")
            Swag.require(expect stream.position() == bytes.count)
            Swag.require(expect stream.readTextChunk(4, encoding).isEmpty())
            stream.close()
        }
    }
}

// Whole-file wide decoding preserves short files at the 64-byte read boundary.
#test
{
    const Padding = "abcdefghijklmnopqrstuvwxyz0123456789"
    const Marker  = "\x00\U0001F600"
    const Partial = [0xA5_u8, 0xBB, 0xCC]
    let fileName = CoreTests.makeFilesystemTestPath("core_file_short_encoded_text.tmp")
    defer discard catch File.delete(fileName)

    for encoding in [Text.Encoding.Utf16Le, .Utf16Be, .Utf32Le, .Utf32Be]
    {
        let unit = Text.unitSize(encoding)
        for includeBom in [false, true]
        {
            let bytes = expect Text.encode("", encoding, includeBom: includeBom)
            Swag.require(bytes.count == (includeBom ? unit : 0))
            discard expect File.writeAllBytes(fileName, bytes.toSlice())
            Swag.require(expect File.readAllText(fileName, encoding: encoding).isEmpty())
        }

        let marker = expect Text.encode(Marker, encoding)
        for rawSize in [63_u64, 64, 65]
        {
            let prefix  = Padding[until (rawSize - unit - marker.count) / unit]
            let content = String.join(prefix, Marker)
            var bytes   = expect Text.encode(content, encoding, includeBom: true)
            let tail    = rawSize % unit
            bytes.add(Partial[until tail])
            Swag.require(bytes.count == rawSize)
            discard expect File.writeAllBytes(fileName, bytes.toSlice())

            let expected = String.join(content, tail ? "\uFFFD" : "")
            let text     = expect File.readAllText(fileName, encoding: encoding)
            Swag.require(text == expected)
            #[Swag.Trusted("The capacity is above the length in this expression, so the byte that follows the text is allocated")]
            {
                Swag.require(text.capacity > text.length and text.storage()[text.length] == 0)
            }
        }
    }
}

// Whole-file decoding preserves text and recovery across a 256 KiB raw input boundary.
#test
{
    func check(fileName: string, encoding: Text.Encoding, bytes: [..] const u8, expected: string)
    {
        discard expect File.writeAllBytes(fileName, bytes)
        let text = expect File.readAllText(fileName, encoding: encoding)
        Swag.require(text == expected)
        #[Swag.Trusted("The capacity is above the length in this expression, so the byte that follows the text is allocated")]
        {
            Swag.require(text.capacity > text.length and text.storage()[text.length] == 0)
        }
    }

    const Window               = 256_u64 * 1024
    const Encodings            = [Text.Encoding.Utf16Le, .Utf16Be, .Utf32Le, .Utf32Be]
    const Malformed: [4][4] u8 = [[0, 0xDC, 0, 0], [0xDC, 0, 0, 0], [0, 0, 0x11, 0], [0, 0x11, 0, 0]]
    const Partial:   [3] u8    = [0xA5, 0xBB, 0xCC]
    const Marker               = "\U0001F600\uFEFF\x00"
    let fileName = CoreTests.makeFilesystemTestPath("core_file_text_window.tmp")
    defer discard catch File.delete(fileName)

    var padding: Array!{u8}
    padding.resize(Window)
    Slice.fill(padding.toSlice(), 'x'_u8)
    for encoding, index in Encodings
    {
        let unit   = Text.unitSize(encoding)
        let prefix = cast(string, padding.toSlice()[until Window / unit - 2])
        var bytes  = expect Text.encode(prefix, encoding, includeBom: true)
        Swag.require(bytes.count == Window - unit)

        // The UTF-16 pair straddles the boundary. In UTF-32 the next window begins with U+FEFF.
        let marker = expect Text.encode(Marker, encoding)
        bytes.add(marker.toSlice())
        bytes.add(Malformed[index][until unit])
        bytes.add(Partial[until unit - 1])
        let expected = String.join(prefix, Marker, "\uFFFD\uFFFD")
        check(fileName, encoding, bytes.toSlice(), expected)
    }

    // Every Windows-1252 code is present, with the euro as the first byte of the next window.
    padding.resize(Window - 128)
    var bytes: Array!{u8}
    bytes.add(padding.toSlice())
    var runes: [256] rune
    for index in runes.count
    {
        let byte = cast(u8, index)
        bytes.add(byte)
        runes[index] = Text.windows1252Rune(byte)
    }

    let codes    = Utf8.fromUnicode(runes)
    let expected = String.join(cast(string, padding.toSlice()), codes)
    check(fileName, .Windows1252, bytes.toSlice(), expected)
}

// A live UTF-16 stream follows a replaced path at the next complete character's byte offset.
#test
{
    let fileName    = CoreTests.makeFilesystemTestPath("core_live_utf16_chunks.tmp")
    let replacement = CoreTests.makeFilesystemTestPath("core_live_utf16_replacement.tmp")
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(replacement)

    for encoding in [Text.Encoding.Utf16Le, .Utf16Be]
    {
        let original = expect Text.encode("A\U0001F600B", encoding)
        discard expect File.writeAllBytes(fileName, original.toSlice())
        var stream = expect File.openReadLive(fileName)

        // The byte limit leaves the surrogate pair for the next chunk.
        Swag.require(expect stream.readTextChunk(5, encoding) == "A")
        Swag.require(expect stream.position() == 2)

        var updated = expect Text.encode("Q\U0001D11EZ", encoding)
        updated.add(0xA5)
        discard expect File.writeAllBytes(replacement, updated.toSlice())
        expect File.move(fileName, replacement)

        Swag.require(expect stream.readTextChunk(5, encoding) == "\U0001D11E")
        Swag.require(expect stream.position() == 6)
        Swag.require(expect stream.readTextChunk(5, encoding) == "Z")
        Swag.require(expect stream.position() == 8)
        Swag.require(expect stream.readTextChunk(5, encoding) == "\uFFFD")
        Swag.require(expect stream.position() == 9)
        Swag.require(expect stream.readTextChunk(5, encoding).isEmpty())
        Swag.require(expect stream.position() == updated.count)

        discard expect File.writeAllBytes(fileName, original.toSlice())
        Swag.require(expect stream.readTextChunk(5, encoding).isEmpty())
        Swag.require(expect stream.position() == updated.count)
    }
}

// A live UTF-8 chunk can be retried at the same offset after a malformed byte is repaired.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_live_utf8_repair.tmp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "headtail")
    var stream = expect File.openReadLive(fileName)
    Swag.require(expect stream.readUtf8Chunk(4) == "head")

    const Malformed: [6] u8 = ['s', 'k', 'i', 'p', 0xFF, 'z']
    discard expect File.writeAllBytes(fileName, Malformed)
    requireError(try stream.readUtf8Chunk(4), Errors.InvalidFormatError)
    Swag.require(expect stream.position() == 4)

    discard expect File.writeAllText(fileName, "goneé!")
    Swag.require(expect stream.readUtf8Chunk(4) == "é!")
    Swag.require(expect stream.position() == 7)
    Swag.require(expect stream.readUtf8Chunk(4).isEmpty())
}

// Live text streams count input bytes even when each returned segment uses more UTF-8 bytes.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_live_windows1252_chunks.tmp")
    defer discard catch File.delete(fileName)

    const Bytes: [7] u8 = [0xE9, 0x80, 'a', '!', 0x93, 'z', 0x94]
    discard expect File.writeAllBytes(fileName, Bytes)
    var stream = expect File.openReadLive(fileName)
    Swag.require(expect stream.readTextChunk(4, .Windows1252) == "é€a!")
    Swag.require(expect stream.position() == 4)
    Swag.require(expect stream.readTextChunk(4, .Windows1252) == "“z”")
    Swag.require(expect stream.position() == 7)
    Swag.require(expect stream.readTextChunk(4, .Windows1252).isEmpty())
}
