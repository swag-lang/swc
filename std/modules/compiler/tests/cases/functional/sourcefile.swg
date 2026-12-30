#global #[Swag.StrictSafety]
#global private

using Core

private func requireLocation(source: *SourceFile, offset, line, column: u32, loc = #callerlocation)
{
    let location = source.locationOf(offset)
    let text     = Format.toString("offset %: %:%", offset, location.line, location.column)
    Swag.require(location.line == line and location.column == column, text, loc)
}

// The text is followed by a padding that is not part of it.
#test
{
    for text in ["", "a", "let x = 1\n"]
    {
        let source = SourceFile.fromText("a.swg", text)
        Swag.require(source.path == "a.swg")
        Swag.require(source.count() == text.count)
        Swag.require(source.text() == text)
        let bytes   = source.bytes.toSlice()
        let padding = bytes[text.count until]
        Swag.require(source.start() == bytes.buffer)
        Swag.require(padding.count == SourceFile.Padding)
        for byte in padding
        {
            Swag.require(byte == 0)
        }
    }
}

// A source owns its bytes.
#test
{
    var text: String = "abc"
    let source       = SourceFile.fromText("a.swg", text)
    text[0] = 'z'
    Swag.require(source.text() == "abc")

    let other = source
    Swag.require(other.text() == "abc" and other.start() != source.start())
}

// A slice is cut at the end of the text.
#test
{
    let source = SourceFile.fromText("a.swg", "abcdef")
    Swag.require(source.slice(0, 3) == "abc")
    Swag.require(source.slice(4, 100) == "ef")
    Swag.require(source.slice(6, 1) == "")
    Swag.require(source.slice(100, 1) == "")
    Swag.require(source.slice(1, Swag.U64.Max) == "bcdef")
}

// Lines and columns count from one, and the three line endings are one line each.
#test
{
    var source = SourceFile.fromText("a.swg", "ab\nc\r\nd\re\n\nf")
    requireLocation(ref source, 0, 1, 1)
    requireLocation(ref source, 1, 1, 2)
    requireLocation(ref source, 2, 1, 3)     // The line ending belongs to its line
    requireLocation(ref source, 3, 2, 1)
    requireLocation(ref source, 5, 2, 3)
    requireLocation(ref source, 6, 3, 1)
    requireLocation(ref source, 8, 4, 1)
    requireLocation(ref source, 10, 5, 1)
    requireLocation(ref source, 11, 6, 1)
    requireLocation(ref source, 12, 6, 2)     // The end of the text
}

#test
{
    var empty = SourceFile.fromText("a.swg", "")
    requireLocation(ref empty, 0, 1, 1)

    var ended = SourceFile.fromText("a.swg", "a\n")
    requireLocation(ref ended, 2, 2, 1)

    var carriage = SourceFile.fromText("a.swg", "a\r")
    requireLocation(ref carriage, 2, 2, 1)

    // A column is a number of bytes.
    var accents = SourceFile.fromText("a.swg", "éa")
    requireLocation(ref accents, 2, 1, 3)
}

// The search agrees with a plain count on every offset.
#test
{
    var text: String
    for i in 200
    {
        for _ in i % 7
        {
            text.append("x")
        }

        text.append(i % 3 == 0 ? "\r\n" : "\n")
    }

    var source = SourceFile.fromText("a.swg", text)
    var line   = 1_u32
    var column = 1_u32
    for i in text.count
    {
        requireLocation(ref source, cast(u32, i), line, column)
        column += 1
        if text[i] == '\n'
        {
            line   += 1
            column = 1
        }
    }
}

// A CRLF can straddle two vectors, and the final CR still starts a line.
#test
{
    let source = SourceFile.fromText("a.swg", "0123456789abcde\r\nx\ry\nz\r")
    let lines  = indexLines(ref source)
    Swag.require(Slice.equals(lines.toSlice(), [0_u32, 17, 19, 21, 23]))
}

// A file reads back, and an absent one fails.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "let a = 1\n"))
    let file   = expect File.MemoryFile.create("a.swg", #move bytes)
    let source = expect SourceFile.fromFile(file.path())
    Swag.require(source.path == file.path())
    Swag.require(source.text() == "let a = 1\n")
    let padded = source.bytes.toSlice()
    Swag.require(source.start() == padded.buffer and padded[source.count()] == 0)
    requireError(try SourceFile.fromFile("absent/source.swg"))
}
