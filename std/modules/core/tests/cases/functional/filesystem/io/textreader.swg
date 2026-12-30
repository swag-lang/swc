#global #[Swag.StrictSafety]
#global private

using Swag

// A leading UTF-8 byte-order mark is not part of the text.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_textreader_utf8_bom.tmp")
    defer discard catch File.delete(fileName)

    let payload: [7] u8 = [0xEF, 0xBB, 0xBF, 'c'_u8, 'o'_u8, 'r'_u8, 'e'_u8]
    discard expect File.writeAllBytes(fileName, payload)

    var reader: File.TextReader
    expect reader.open(fileName)
    defer reader.close()
    let content = expect reader.readToEnd()
    Swag.require(content == "core")
}

// A file containing only the preamble has no line.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_textreader_bom_only.tmp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, [0xEF_u8, 0xBB, 0xBF])

    var reader: File.TextReader
    expect reader.open(fileName)
    defer reader.close()
    var line = String.from("stale")
    Swag.require(not (expect reader.readLine(ref line)))
    Swag.require(line.isEmpty())
    Swag.require(expect reader.readToEnd().isEmpty())
}

// Reading one full payload leaves room for a terminator and explicitly writes it.
#test
{
    const PayloadSize = StringSmallSize + 1
    const ScratchSize = 4 * PayloadSize
    let fileName = CoreTests.makeFilesystemTestPath("core_textreader_terminated.tmp")
    defer discard catch File.delete(fileName)
    var payload: [PayloadSize] u8
    Slice.fill(payload[0 to], 'x'_u8)
    discard expect File.writeAllBytes(fileName, payload)

    var reader: File.TextReader
    expect reader.open(fileName)
    defer reader.close()
    var scratch: ScratchAllocator
    scratch.setCapacity(ScratchSize, unwrap Swag.getContext().allocator)
    defer scratch.release()
    var allocator: IAllocator
    #[Swag.Trusted("The allocator is a local of this test: its release runs after what it gave is dropped")]
    {
        allocator = ref scratch
    }

    scope
    {
        let storage = Memory.alloc(ScratchSize, allocator)
        #[Swag.Trusted("The allocation above has this count of bytes")]
        {
            Memory.set(storage, 0xA5, ScratchSize)
        }
    }

    scratch.releaseAll()
    Memory.withAllocator(allocator)
    {
        let content = expect reader.readToEnd()
        Swag.require(Slice.equals(content.toSlice(), payload))
        Swag.require(content.capacity > content.length)
        #[Swag.Trusted("A String keeps a zero byte after its text, so the byte that follows the text is allocated")]
        {
            Swag.require(content.storage()[content.length] == 0)
        }
    }
}

// Lines end with '\n', '\r\n', or the end of the file, and keep no end-of-line character.
// The BOM and first CRLF leave the next long-word scan at an unaligned byte offset.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_textreader_lines.tmp")
    defer discard catch File.delete(fileName)

    let payload: [21] u8 = [0xEF, 0xBB, 0xBF, 'a'_u8, 'l'_u8, 'p'_u8, 'h'_u8, 'a'_u8, '\r'_u8, '\n'_u8, 'b'_u8, 'e'_u8, 't'_u8, 'a'_u8, '\n'_u8, '\n'_u8, 'g'_u8, 'a'_u8, 'm'_u8, 'm'_u8, 'a'_u8]
    discard expect File.writeAllBytes(fileName, payload)

    let lines = expect File.readAllLines(fileName)
    Swag.require(lines.count == 4)
    Swag.require(lines[0] == "alpha")
    Swag.require(lines[1] == "beta")
    Swag.require(lines[2] == "")
    Swag.require(lines[3] == "gamma")
}

// Text written by writeAllText reads back unchanged, whole or line by line.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_textreader_roundtrip.tmp")
    defer discard catch File.delete(fileName)

    var content: String
    for _ in 40
    {
        content += "2x3x4\n"
    }

    Swag.require(expect File.writeAllText(fileName, content) == 240)

    let text = expect File.readAllText(fileName)
    Swag.require(text == content)

    var lineCount = 0
    var totalSize = 0_u64
    expect File.readEachLine(fileName)
    {
        lineCount += 1
        totalSize += line.length
    }

    Swag.require(lineCount == 40)
    Swag.require(totalSize == 200)
}

// Writing lines adds one LF after each item, preserves empty lines, and handles no items.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_textwriter_lines.tmp")
    defer discard catch File.delete(fileName)

    var lines: Array!{string}
    lines.add("first")
    lines.add("")
    lines.add("third")
    Swag.require(expect File.writeAllLines(fileName, lines) == 13)
    Swag.require(expect File.readAllText(fileName) == "first\n\nthird\n")

    var empty: Array!{string}
    Swag.require(expect File.writeAllLines(fileName, empty) == 0)
    Swag.require(expect File.readAllText(fileName).isEmpty())
}

// Writing lines preserves their bytes across the buffered prefix, direct write, and final flush.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_textwriter_long_lines.tmp")
    defer discard catch File.delete(fileName)

    var longLine: Array!{u8}
    longLine.resize(ByteSink.WindowSize + 11)
    for ref value, index in longLine
    {
        deref value = cast(u8, ('a'_u64 + index % 26))
    }

    longLine[ByteSink.WindowSize - 1] = '\r'
    longLine[ByteSink.WindowSize]     = '\n'
    longLine[ByteSink.WindowSize + 1] = 0

    let longText = cast(string, longLine.toSlice())
    var lines: Array!{string}
    lines.add(["", "first\r\n\x00go", ""])
    lines.add(longText)
    lines.add(["", "last\x00\r", ""])
    let written = expect File.writeAllLines(fileName, lines)
    let actual  = expect File.readAllBytes(fileName)

    const Prefix = "\nfirst\r\n\x00go\n\n"
    const Suffix = "\n\nlast\x00\r\n\n"
    let suffixStart   = Prefix.count + longLine.count
    let expectedCount = suffixStart + Suffix.count
    Swag.require(written == expectedCount and actual.count == expectedCount)
    let bytes = actual.toSlice()
    Swag.require(Slice.equals(bytes[until Prefix.count], Prefix))
    Swag.require(Slice.equals(bytes[Prefix.count until suffixStart], longLine.toSlice()))
    Swag.require(Slice.equals(bytes[suffixStart until bytes.count], Suffix))
}

// Whole-file normalization preserves content, including across the old line reader's refill boundary.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_textreader_normalize.tmp")
    defer discard catch File.delete(fileName)

    const Bom      = "\uFEFF"
    const Boundary = 64 * 1024
    const Tail     = "\r\nfirst\ra\x00😀\n\nlast"
    const Expected = "\nfirst\na\x00😀\n\nlast\n"
    var prefix: [Boundary - Bom.count - 1] u8
    Slice.fill(prefix[0 to], 'a'_u8)
    var source: String = Bom
    source.append(cast(string, prefix))
    source.append(Tail)

    discard expect File.writeAllText(fileName, source)
    let text  = expect File.readAllText(fileName, normalizeEol: true)
    let bytes = text.toSlice()
    Swag.require(bytes.count == prefix.count + Expected.count)
    Swag.require(Slice.equals(bytes[until prefix.count], prefix))
    Swag.require(Slice.equals(bytes[prefix.count to], Expected))
    #[Swag.Trusted("The capacity is above the length in this expression, so the byte that follows the text is allocated")]
    {
        Swag.require(text.capacity > text.length and text.storage()[text.length] == 0)
    }

    // A final line ending needs no additional LF, and a bare BOM supplies no line.
    for ended in ["one\n", "one\r", "one\r\n"]
    {
        discard expect File.writeAllText(fileName, ended)
        Swag.require(expect File.readAllText(fileName, normalizeEol: true) == "one\n")
    }

    discard expect File.writeAllText(fileName, Bom)
    Swag.require(expect File.readAllText(fileName, normalizeEol: true).isEmpty())

    const Malformed: [8] u8 = [0xEF, 0xBB, 0xBF, 'o', 'k', '\r', '\n', 0xC3]
    discard expect File.writeAllBytes(fileName, Malformed)
    requireError(try File.readAllText(fileName, normalizeEol: true), Errors.InvalidFormatError)
}

// A reader can be opened again once closed, on another file, and reads that file from its start.
#test
{
    let first  = CoreTests.makeFilesystemTestPath("core_textreader_reopen_first.tmp")
    let second = CoreTests.makeFilesystemTestPath("core_textreader_reopen_second.tmp")
    defer discard catch File.delete(first)
    defer discard catch File.delete(second)
    discard expect File.writeAllText(first, "first\nline\n")
    discard expect File.writeAllText(second, "second\n")

    var reader: File.TextReader
    var line:   String
    expect reader.open(first)
    Swag.require(expect reader.readLine(ref line))
    Swag.require(line == "first")
    reader.close()

    expect reader.open(second)
    defer reader.close()
    Swag.require(expect reader.readLine(ref line))
    Swag.require(line == "second")
}

// TextReader rejects malformed UTF-8 in a line and in an unterminated final line.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_textreader_invalid_utf8.tmp")
    defer discard catch File.delete(fileName)

    discard expect File.writeAllBytes(fileName, ['a'_u8, 0xFF, '\n'_u8])
    var reader: File.TextReader
    expect reader.open(fileName)
    defer reader.close()

    var line: String
    requireError(try reader.readLine(ref line), Errors.InvalidFormatError)

    reader.close()
    discard expect File.writeAllBytes(fileName, ['a'_u8, 0xC3])
    expect reader.open(fileName)
    requireError(try reader.readLine(ref line), Errors.InvalidFormatError)

    reader.close()
    expect reader.open(fileName)
    requireError(try reader.readToEnd(), Errors.InvalidFormatError)
}

// UTF-8 validation belongs to the line being read, including at delimiter scan boundaries.
#test
{
    const Lengths = [7_u64, 8, 9, 15, 16, 17, 31, 32, 33]
    const Endings = ["\n", "\r\n"]
    const Ascii   = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
    const Tail    = "\x00\U0001F642"
    const Malformed: [2] u8 = [0x80, 'x']
    let fileName = CoreTests.makeFilesystemTestPath("core_textreader_delimiter_lanes.tmp")
    defer discard catch File.delete(fileName)

    var payload: ConcatBuffer
    for length in Lengths
    {
        for ending in Endings
        {
            payload.addBytes(Ascii[until length])
            payload.addBytes(ending)
            payload.addBytes(Malformed)
            payload.addBytes(ending)
            payload.addBytes(Ascii[until length - Tail.count])
            payload.addBytes(Tail)
            payload.addBytes(ending)
        }
    }

    discard expect File.writeAllBytes(fileName, payload)
    var reader: File.TextReader
    expect reader.open(fileName)
    defer reader.close()

    var line: String
    for length in Lengths
    {
        let expected = String.join(Ascii[until length - Tail.count], Tail)
        for _ in Endings.count
        {
            Swag.require(expect reader.readLine(ref line) and Slice.equals(line.toSlice(), Ascii[until length]))
            requireError(try reader.readLine(ref line), Errors.InvalidFormatError)
            Swag.require(expect reader.readLine(ref line) and Slice.equals(line.toSlice(), expected.toSlice()))
        }
    }

    Swag.require(not (expect reader.readLine(ref line)) and line.isEmpty())
}

// An empty file has no line, and both reader operations return empty results at end of file.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_textreader_empty.tmp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "")

    var reader: File.TextReader
    expect reader.open(fileName)
    defer reader.close()

    var line = String.from("stale")
    Swag.require(not (expect reader.readLine(ref line)))
    Swag.require(line.isEmpty())
    Swag.require(expect reader.readToEnd().isEmpty())
}

// Reading to the end after one line preserves the remaining line endings and text.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_textreader_line_then_end.tmp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "first\r\nsecond\nthird")

    var reader: File.TextReader
    expect reader.open(fileName)
    defer reader.close()

    var line: String
    Swag.require(expect reader.readLine(ref line) and line == "first")
    Swag.require(expect reader.readToEnd() == "second\nthird")
}

// A prefetched tail preserves its bytes across refills and subsequent reads at EOF.
#test
{
    const Window     = 64 * 1024_u64
    const Bom        = "\uFEFF"
    const TailStart  = Window + 1
    const RuneStart  = 2 * Window - 2
    const TailPrefix = "\uFEFFtail\x00pre\r\n"
    const Ending     = "\U0001F642\r\nlast"
    var payload: [RuneStart + Ending.count] u8
    #assert(payload.count - TailStart > Window)

    Slice.copy(payload[0 until Bom.count], Bom)
    Slice.fill(payload[Bom.count until Bom.count + Window - Bom.count - 1], 'a'_u8)
    payload[Window - 1] = '\r'
    payload[Window]     = '\n'
    Slice.copy(payload[TailStart until TailStart + TailPrefix.count], TailPrefix)
    let pattern = cast([..] const u8, "x9Z\r\nq")
    for index in RuneStart - TailStart - TailPrefix.count
    {
        payload[TailStart + TailPrefix.count + index] = pattern[index % pattern.count]
    }

    Slice.copy(payload[RuneStart until RuneStart + Ending.count], Ending)
    let fileName = CoreTests.makeFilesystemTestPath("core_textreader_large_tail.tmp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, payload)

    var reader: File.TextReader
    expect reader.open(fileName)
    defer reader.close()
    var line: String
    Swag.require(expect reader.readLine(ref line))
    Swag.require(Slice.equals(line.toSlice(), payload[Bom.count until Window - 1]))
    let tail = expect reader.readToEnd()
    Swag.require(Slice.equals(tail.toSlice(), payload[TailStart to]))
    #[Swag.Trusted("The capacity is above the length in this expression, so the byte that follows the text is allocated")]
    {
        Swag.require(tail.capacity > tail.length and tail.storage()[tail.length] == 0)
    }

    for _ in 2
    {
        Swag.require(expect reader.readToEnd().isEmpty())
        line = "stale"
        Swag.require(not (expect reader.readLine(ref line)))
        Swag.require(line.isEmpty())
    }

    // Replace the first continuation byte beyond the second window boundary.
    reader.close()
    payload[2 * Window] = 'A'
    discard expect File.writeAllBytes(fileName, payload)
    expect reader.open(fileName)
    Swag.require(expect reader.readLine(ref line))
    requireError(try reader.readToEnd(), Errors.InvalidFormatError)
}

// A CR at the end of the 64 KiB read window consumes a following LF from the next refill.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_textreader_crlf_refill.tmp")
    defer discard catch File.delete(fileName)

    var payload: [64 * 1024 + 5] u8
    for index in 64 * 1024 - 1
    {
        payload[index] = 'a'_u8
    }

    payload[64 * 1024 - 1] = '\r'_u8
    payload[64 * 1024]     = '\n'_u8
    Slice.copy(payload[64 * 1024 + 1 until 64 * 1024 + 1 + 4], "tail"[0 until 4])
    discard expect File.writeAllBytes(fileName, payload)

    var reader: File.TextReader
    expect reader.open(fileName)
    defer reader.close()

    var line: String
    Swag.require(expect reader.readLine(ref line))
    Swag.require(line.length == 64 * 1024 - 1)
    Swag.require(line[0] == 'a' and line[line.length - 1] == 'a')
    Swag.require(expect reader.readLine(ref line) and line == "tail")
    let hasMoreLines = expect reader.readLine(ref line)
    Swag.require(not hasMoreLines)
}
