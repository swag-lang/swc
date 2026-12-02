#global if #command == Swag.CompilerCommand.Test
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
                swap(&bytes[index * 2], &bytes[index * 2 + 1])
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
            for tailLength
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
