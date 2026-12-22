#global private

using Swag, Core.Errors

// A byte depends on its offset within the window and the window number.
func sourcePattern(index: u64)->u8
{
    let window = index / ByteSource.WindowSize
    return cast(u8, ((index * 7 + window * 31 + 3) & 0xFF))
}

func sourceMatches(bytes: [..] const u8, start: u64)->bool
{
    for value, index in bytes where value != sourcePattern(start + index)
    {
        return false
    }

    return true
}

// A test can catch a rejected peek without asking for a replacement slice.
func checkPeek(source: *ByteSource, count: u64) fail { discard try source.peek(count) }

// Writes a fixture of `count` pattern bytes and returns its path.
func writeSourceFixture(name: string, count: u64)->String
{
    var bytes: Array!{u8}
    bytes.resize(count)
    for index in count
    {
        bytes[index] = sourcePattern(index)
    }

    let fileName = CoreTests.makeFilesystemTestPath(name)
    discard expect File.writeAllBytes(fileName, bytes.toSlice())
    return fileName
}

// A memory source is a cursor over borrowed bytes: every positioning operation and every read
// answers from the slice, and a peek returns everything that remains.
#test
{
    const Bytes: [8] u8 = [1, 2, 3, 4, 5, 6, 7, 8]
    var source = ByteSource.openMemory(Bytes)
    Swag.require(source.isOpen())
    Swag.require(not (source.path()).count)
    Swag.require(source.size() == 8 and source.position() == 0 and source.remaining() == 8)
    Swag.require(not source.isAtEnd())

    var versionError: Swag.Error
    discard catch source.fileVersion() into versionError
    Swag.require(versionError.value() is BadParameterError)
    var mapError: Swag.Error
    discard catch source.mapFile() into mapError
    Swag.require(mapError.value() is BadParameterError)
    Swag.require(expect source.readByte() == 1)
    expect source.skip(2)
    var pair: [2] u8
    expect source.readExact(pair)
    Swag.require(pair[0] == 4 and pair[1] == 5)
    Swag.require(source.position() == 5)

    let rest = expect source.peek(1)
    Swag.require(rest.count == 3 and rest[0] == 6 and rest[2] == 8)
    Swag.require(source.position() == 5)

    expect source.seek(8)
    Swag.require(source.isAtEnd() and not source.remaining())

    // At the end there is nothing to peek at, and asking for nothing is not an error.
    discard expect source.peek(0)

    var pastEndOutcome: Swag.Error
    discard catch source.readByte() into pastEndOutcome
    let pastEnd = pastEndOutcome.value()
    Swag.require(pastEnd is InvalidFormatError)
    var pastSeekOutcome: Swag.Error
    discard catch source.seek(9) into pastSeekOutcome
    let pastSeek = pastSeekOutcome.value()
    Swag.require(pastSeek is InvalidFormatError)
    var pastPeekOutcome: Swag.Error
    catch checkPeek(ref source, 1) into pastPeekOutcome
    let pastPeek = pastPeekOutcome.value()
    Swag.require(pastPeek is InvalidFormatError)
    expect source.seek(6)
    var pastSkipOutcome: Swag.Error
    discard catch source.skip(3) into pastSkipOutcome
    let pastSkip = pastSkipOutcome.value()
    Swag.require(pastSkip is InvalidFormatError)

    // An at-most read stops at the end and reports how much it delivered.
    var tail: [8] u8
    Swag.require(expect source.read(tail) == 2)
    Swag.require(tail[0] == 7 and tail[1] == 8)
    Swag.require(not (expect source.read(tail)))

    source.close()
    Swag.require(not source.isOpen() and not source.size())
    source.close()
}

// Typed reads take the declared byte order, not the host's, and a struct reads as it is laid out.
#test
{
    struct Header
    {
        tag:  u8
        size: u8
    }

    const Bytes: [8] u8 = [0x34, 0x12, 0xAA, 0xBB, 0xCC, 0xDD, 7, 9]
    var source = ByteSource.openMemory(Bytes)
    Swag.require(expect source.readLittleEndian!{u16}() == 0x1234)
    Swag.require(expect source.readBigEndian!{u32}() == 0xAABBCCDD)
    let header = expect source.readNative!{Header}()
    Swag.require(header.tag == 7 and header.size == 9)
    Swag.require(source.isAtEnd())
}

// Typed values read identically from memory, a cached file window, and across its edge.
#test
{
    func checkTypedValues(source: *ByteSource, split: u64)
    {
        discard expect source.peek(1)
        Swag.require(expect source.readByte() == 0xD2)
        Swag.require(expect source.readLittleEndian!{u16}() == 0x1234)
        Swag.require(expect source.readNative!{u32}() == Math.littleEndianToNative(0x7893BCF5_u32))
        Swag.require(expect source.readByte() == 0xAE)
        Swag.require(source.position() == 8)

        expect source.seek(split)
        Swag.require(expect source.readLittleEndian!{u32}() == 0x87654321)
        Swag.require(source.position() == split + 4)
        Swag.require(expect source.readByte() == 0x29)
        Swag.require(expect source.readLittleEndian!{u16}() == 0x6D4B)

        let before = source.position()
        Swag.require(before == split + 7 and source.remaining() == 2)
        var outcome: Swag.Error
        discard catch source.readNative!{u32}() into outcome
        Swag.require(outcome.value() is InvalidFormatError)
        Swag.require(source.position() == before)
        Swag.require(expect source.readLittleEndian!{u16}() == 0xA18F)
        Swag.require(source.isAtEnd())
    }

    const Split        = ByteSource.WindowSize - 2
    const Head: [8] u8 = [0xD2, 0x34, 0x12, 0xF5, 0xBC, 0x93, 0x78, 0xAE]
    const Edge: [9] u8 = [0x21, 0x43, 0x65, 0x87, 0x29, 0x4B, 0x6D, 0x8F, 0xA1]
    var bytes: Array!{u8}
    bytes.resize(Split)
    bytes.fill(0xA5)
    Memory.copy(bytes.storage(), Head.buffer, Head.count)
    bytes.add(Edge)

    let path = CoreTests.makeFilesystemTestPath("bytesource_typed_window.bin")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    var file   = expect ByteSource.openFile(path)
    var memory = ByteSource.openMemory(bytes.toSlice())
    checkTypedValues(ref file, Split)
    checkTypedValues(ref memory, Split)
}

// Native reads must reject owned headers before initializing from raw bytes or advancing.
#test
{
    var bytes: [#sizeof(String)] u8
    var source = ByteSource.openMemory(bytes)

    var errorOutcome: Swag.Error
    discard catch source.readNative!{String}() into errorOutcome
    Swag.require(errorOutcome.value() is BadParameterError)
    Swag.require(source.position() == 0 and source.remaining() == bytes.count)
}

// A signed field reads with its exact bit pattern; the ascender and descender of a font table
// are the shape that exposed this.
#test
{
    const Bytes: [9] u8 = [0x03, 0x20, 0xFC, 0xE0, 0xFF, 0xFE, 0xEE, 0x90, 0x9C]
    var source = ByteSource.openMemory(Bytes)
    Swag.require(expect source.readBigEndian!{s16}() == 800)
    Swag.require(expect source.readBigEndian!{s16}() == -800)
    Swag.require(expect source.readBigEndian!{s32}() == -70000)
    Swag.require(expect source.readBigEndian!{s8}() == -100)
    Swag.require(source.isAtEnd())
}

// CRLF and LF lines each accept their exact byte limit; a line that never ends is refused at its
// bound rather than read to the end of the stream.
#test
{
    let text   = "first\r\nsecond\nunterminated"
    var source = ByteSource.openMemory(cast([..] const u8, text))
    Swag.require(expect source.readLine(6) == "first")
    Swag.require(expect source.readLine(6) == "second")
    Swag.require(source.position() == 14)

    var tooLongOutcome: Swag.Error
    discard catch source.readLine(4) into tooLongOutcome
    let tooLong = tooLongOutcome.value()
    Swag.require(tooLong is InvalidFormatError)
    expect source.seek(14)
    var noTerminatorOutcome: Swag.Error
    discard catch source.readLine(64) into noTerminatorOutcome
    let noTerminator = noTerminatorOutcome.value()
    Swag.require(noTerminator is InvalidFormatError)
}

// A file source reads through one window: reads that cross its edges, reads that skip it
// because they are larger than it, and reads after a seek all return the bytes of the file.
#test
{
    const Count = 3 * ByteSource.WindowSize + 1234
    let fileName = writeSourceFixture("bytesource_window.bin", Count)
    defer discard catch File.delete(fileName)

    var source = expect ByteSource.openFile(fileName.toString())
    Swag.require(source.isOpen())
    Swag.require(source.path() == fileName.toString())
    Swag.require(source.size() == Count)
    let version = expect source.fileVersion()
    Swag.require(version.sameVersion(expect File.version(fileName)) and not source.position())
    let region = expect source.mapFile()
    Swag.require(region.length == Count and region.access == .Read and not source.position())
    Swag.require(sourceMatches(region.bytes(), 0))

    // Small reads walk across the first window boundary one hundred bytes at a time.
    var small: [100] u8
    var at = 0_u64
    while at + 100 <= ByteSource.WindowSize + 500
    {
        expect source.readExact(small)
        Swag.require(sourceMatches(small, at))
        at += 100
    }

    Swag.require(source.position() == at)

    // A read larger than the window bypasses it and lands where the position says.
    var large: Array!{u8}
    large.resize(ByteSource.WindowSize + 77)
    expect source.readExact(large.toSlice())
    Swag.require(sourceMatches(large.toSlice(), at))
    at += large.count
    Swag.require(source.position() == at)

    // The window is stale after the bypass, and a small read right after it still answers.
    expect source.readExact(small)
    Swag.require(sourceMatches(small, at))

    // Seeking anywhere reads what is there, including the last byte of the file.
    expect source.seek(Count - 1)
    Swag.require(expect source.readByte() == sourcePattern(Count - 1))
    Swag.require(source.isAtEnd())
    expect source.seek(12345)
    Swag.require(expect source.readByte() == sourcePattern(12345))

    // Seek between the same local offset in three windows and read what each peek found.
    for window in [2_u64, 0, 1]
    {
        let offset = window * ByteSource.WindowSize + 7
        expect source.seek(offset)
        let preview = expect source.peek(small.count)
        Swag.require(sourceMatches(preview[until small.count], offset))
        Swag.require(source.position() == offset)
        expect source.readExact(small)
        Swag.require(sourceMatches(small, offset) and source.position() == offset + small.count)
    }

    // An at-most read at the tail returns the bytes that remain.
    expect source.seek(Count - 10)
    Swag.require(expect source.read(small) == 10)
    Swag.require(sourceMatches(small[0 until 10], Count - 10))

    source.close()
    Swag.require(not source.isOpen())
    Swag.require(sourceMatches(region.bytes()[Count - 10 until Count], Count - 10))
}

// A peek on a file source answers at least what was asked for and reads ahead as far as the
// window goes, refills only when the request leaves the window, and grows the window when the
// request is larger than it.
#test
{
    const Count = 2 * ByteSource.WindowSize + 999
    let fileName = writeSourceFixture("bytesource_peek.bin", Count)
    defer discard catch File.delete(fileName)

    var source = expect ByteSource.openFile(fileName.toString())

    let head = expect source.peek(16)
    Swag.require(head.count == ByteSource.WindowSize)
    Swag.require(sourceMatches(head, 0))
    Swag.require(source.position() == 0)

    // A zero minimum still exposes the read window at an exact boundary.
    expect source.seek(ByteSource.WindowSize)
    let next = expect source.peek(0)
    Swag.require(next.count == ByteSource.WindowSize)
    Swag.require(sourceMatches(next, ByteSource.WindowSize))
    expect source.seek(0)
    discard expect source.peek(16)

    // A scanner that advances inside the window keeps reading the same fill.
    expect source.skip(1000)
    let inside = expect source.peek(16)
    Swag.require(inside.count == ByteSource.WindowSize - 1000)
    Swag.require(sourceMatches(inside, 1000))

    // A request that leaves the window refills it from the read position.
    expect source.seek(ByteSource.WindowSize - 8)
    let straddling = expect source.peek(16)
    Swag.require(straddling.count == ByteSource.WindowSize)
    Swag.require(sourceMatches(straddling, ByteSource.WindowSize - 8))

    // A request larger than the window is honored whole.
    expect source.seek(5)
    let grown = expect source.peek(ByteSource.WindowSize + 500)
    Swag.require(grown.count >= ByteSource.WindowSize + 500)
    Swag.require(sourceMatches(grown, 5))

    // The tail answers what remains, and nothing past it.
    expect source.seek(Count - 3)
    let tail = expect source.peek(3)
    Swag.require(tail.count == 3)
    Swag.require(sourceMatches(tail, Count - 3))
    var pastEndOutcome: Swag.Error
    catch checkPeek(ref source, 4) into pastEndOutcome
    let pastEnd = pastEndOutcome.value()
    Swag.require(pastEnd is InvalidFormatError)

    // A peek consumes nothing, so the read that follows starts where the peek looked.
    var bytes: [3] u8
    expect source.readExact(bytes)
    Swag.require(sourceMatches(bytes, Count - 3))
    Swag.require(source.isAtEnd())
}

// Shortening an open file makes an uncached peek fail without moving the read position.
#test
{
    const InitialSize = 3 * ByteSource.WindowSize
    const PeekOffset  = 2 * ByteSource.WindowSize + 7
    const ShortSize   = PeekOffset + 5
    const PeekSize    = 16_u64
    let path = writeSourceFixture("bytesource_shortened.bin", InitialSize)
    defer discard catch File.delete(path)

    var source = expect ByteSource.openFile(path, share: .ReadWrite)
    discard expect source.peek(1)
    scope
    {
        var editor = expect File.open(path, .Open, .Write, .ReadWrite)
        expect editor.resize(ShortSize)
    }

    expect source.seek(PeekOffset)
    Swag.require(source.remaining() >= PeekSize)
    var outcome: Swag.Error
    catch checkPeek(ref source, PeekSize) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    Swag.require(source.position() == PeekOffset)

    expect source.seek(0)
    Swag.require(expect source.readByte() == sourcePattern(0))
}

// A typed read keeps its starting position when a refill fails after copying cached bytes.
#test
{
    const InitialSize      = 3 * ByteSource.WindowSize
    const Offset           = ByteSource.WindowSize - 2
    const Restored: [2] u8 = [0xDE, 0xAD]
    let path = writeSourceFixture("bytesource_shortened_typed.bin", InitialSize)
    defer discard catch File.delete(path)

    var source = expect ByteSource.openFile(path, share: .ReadWrite)
    let first  = expect source.peek(1)
    Swag.require(first.count == ByteSource.WindowSize)
    expect source.seek(Offset)

    var editor = expect File.open(path, .Open, .Write, .ReadWrite)
    expect editor.resize(ByteSource.WindowSize)
    var outcome: Swag.Error
    discard catch source.readLittleEndian!{u32}() into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    Swag.require(source.position() == Offset)

    expect editor.resize(InitialSize)
    expect editor.writeAllAt(ByteSource.WindowSize, Restored)
    editor.close()

    let expected = Math.make32(Restored[1], Restored[0], sourcePattern(Offset + 1), sourcePattern(Offset))
    Swag.require(expect source.readLittleEndian!{u32}() == expected)
    Swag.require(source.position() == Offset + #sizeof(u32))
}

// CR and LF can land on opposite sides of a window, even at the exact byte limit.
#test
{
    let path = CoreTests.makeFilesystemTestPath("bytesource_split_line.txt")
    defer discard catch File.delete(path)
    var bytes: Array!{u8}
    bytes.resize(ByteSource.WindowSize + 3)
    bytes.fill('a')
    bytes[ByteSource.WindowSize - 1] = '\r'
    bytes[ByteSource.WindowSize]     = '\n'
    bytes[ByteSource.WindowSize + 2] = '\n'
    discard expect File.writeAllBytes(path, bytes.toSlice())

    var source = expect ByteSource.openFile(path)
    let line   = expect source.readLine(ByteSource.WindowSize)
    Swag.require(Slice.equals(line.toSlice(), bytes.toSlice()[until ByteSource.WindowSize - 1]))
    Swag.require(source.position() == ByteSource.WindowSize + 1)
    Swag.require(expect source.readLine(1) == "a")
    Swag.require(source.isAtEnd())
}

// Text lines and typed values read the same from a file as from memory.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("bytesource_lines.txt")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, cast([..] const u8, "HEADER 1\r\nFRAME\n\x01\x02\x03\x04"))

    var source = expect ByteSource.openFile(fileName.toString())
    Swag.require(expect source.readLine(32) == "HEADER 1")
    Swag.require(expect source.readLine(32) == "FRAME")
    Swag.require(expect source.readBigEndian!{u32}() == 0x01020304)
    Swag.require(source.isAtEnd())
}

// A file that does not exist fails to open rather than opening empty.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("bytesource_missing.bin")
    var errOutcome: Swag.Error
    discard catch ByteSource.openFile(fileName.toString()) into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
}

// Presents the odd-numbered stored bytes as one stream, as a container presents one of its tracks.
struct OddBytes
{
    count: u64
}

impl IByteLayout for OddBytes
{
    mtd const impl size()->u64 => .count

    mtd const impl read(stored: *ByteSource, offset: u64, buffer: [..] u8) fail
    {
        for index in buffer.count
        {
            try stored.readStored((offset + index) * 2 + 1, buffer[index until index + 1])
        }
    }
}

func checkOddBytes(source: *ByteSource, count: u64)
{
    Swag.require(source.size() == count and source.position() == 0)
    Swag.require(expect source.readByte() == sourcePattern(1))

    expect source.seek(count - 3)
    let tail = expect source.peek(3)
    Swag.require(tail.count == 3 and tail[2] == sourcePattern(count * 2 - 1))
    expect source.skip(3)
    Swag.require(source.isAtEnd())

    expect source.seek(5)
    var middle: [100] u8
    expect source.readExact(middle)
    for value, index in middle
    {
        Swag.require(value == sourcePattern((index + 5) * 2 + 1))
    }

    var rejected: Swag.Error
    discard catch source.mapFile() into rejected
    Swag.require(rejected.value() is BadParameterError)
    catch source.seek(count + 1) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// A layout reads the same through a file and through memory, and leaves the first source alone.
#test
{
    const Count = 1000_u64
    let fileName = writeSourceFixture("layout.bin", Count * 2)
    let bytes    = expect File.readAllBytes(fileName)
    var odd      = OddBytes{Count}
    let layout: IByteLayout = ref odd

    var file = expect ByteSource.openFile(fileName)
    expect file.seek(7)
    var presented = expect file.openLayout(layout)
    checkOddBytes(ref presented, Count)
    Swag.require(file.position() == 7 and file.size() == Count * 2)

    var direct = expect ByteSource.openFile(fileName, .Read, layout)
    checkOddBytes(ref direct, Count)

    let memory = ByteSource.openMemory(bytes.toSlice())
    var view   = expect memory.openLayout(layout)
    checkOddBytes(ref view, Count)

    // Stored bytes stay reachable below the layout, and stay bounded.
    var pair: [2] u8
    expect view.readStored(Count * 2 - 2, pair)
    Swag.require(pair[0] == sourcePattern(Count * 2 - 2) and pair[1] == sourcePattern(Count * 2 - 1))
    var rejected: Swag.Error
    catch view.readStored(Count * 2 - 1, pair) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
    catch direct.readStored(Count * 2 - 1, pair) into rejected
    Swag.require(rejected.value() is InvalidFormatError)

    let closed = ByteSource{}
    discard catch closed.openLayout(layout) into rejected
    Swag.require(rejected.value() is BadParameterError)
}

// A stream of no bytes reads as one, though an empty array has no storage to point at.
#test
{
    var empty: Array!{u8}
    var source = ByteSource.openMemory(empty.toSlice())
    Swag.require(source.size() == 0 and source.remaining() == 0)
    expect source.readStored(0, [])
    var buffer: [4] u8
    Swag.require((expect source.read(buffer)) == 0)

    var error: Swag.Error
    discard catch source.readStored(0, buffer) into error
    Swag.require(error.value() is InvalidFormatError)

    var odd:    OddBytes
    let layout: IByteLayout = ref odd
    let view = expect source.openLayout(layout)
    Swag.require(view.size() == 0)
}
