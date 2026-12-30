#global #[Swag.StrictSafety]
#global private

using Swag, Core.Errors

#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_encoded_text.tmp")
    defer discard catch File.delete(fileName)

    let utf16Bytes   = expect File.writeAllText(fileName, "A€", encoding: .Utf16Be, includeBom: true)
    let utf16Expected: [6] u8 = [0xFE, 0xFF, 0, 'A', 0x20, 0xAC]
    let writtenUtf16 = expect File.readAllBytes(fileName)
    Swag.require(utf16Bytes == utf16Expected.count)
    Swag.require(Slice.equals(writtenUtf16.toSlice(), utf16Expected))

    let windowsBytes   = expect File.writeAllText(fileName, "café €", encoding: .Windows1252, includeBom: true)
    let windowsExpected: [6] u8 = ['c', 'a', 'f', 0xE9, ' ', 0x80]
    let writtenWindows = expect File.readAllBytes(fileName)
    Swag.require(windowsBytes == windowsExpected.count)
    Swag.require(Slice.equals(writtenWindows.toSlice(), windowsExpected))
}

// UTF-8 output preserves the supplied bytes and counts only the requested preamble and payload.
#test
{
    const Bom: [3] u8 = [0xEF, 0xBB, 0xBF]
    const Pattern     = "aB9\r\nz?"
    const Tail        = "\x00\U0001F642!"
    let fileName = CoreTests.makeFilesystemTestPath("core_file_write_utf8_text.tmp")
    defer discard catch File.delete(fileName)

    var prefix: [64 * 1024 + 1] u8
    for ref byte, index in prefix
    {
        deref byte = Pattern[index % Pattern.count]
    }

    let text = String.join(cast(string, prefix[0 to]), Tail)
    for includeBom in [false, true]
    {
        let bomCount   = includeBom ? Bom.count : 0_u64
        let preamble   = Bom[until bomCount]
        let emptyCount = expect File.writeAllText(fileName, "", encoding: .Utf8, includeBom: includeBom)
        let empty      = expect File.readAllBytes(fileName)
        Swag.require(emptyCount == bomCount and Slice.equals(empty.toSlice(), preamble))

        let written = expect File.writeAllText(fileName, text, encoding: .Utf8, includeBom: includeBom)
        let actual  = expect File.readAllBytes(fileName)
        let bytes   = actual.toSlice()
        Swag.require(written == bomCount + text.count and bytes.count == written)
        Swag.require(Slice.equals(bytes[until bomCount], preamble))
        Swag.require(Slice.equals(bytes[bomCount to], text.toSlice()))
    }
}

#test
{
    const Existing = "keep this content"
    let fileName = CoreTests.makeFilesystemTestPath("core_file_encoding_failure.tmp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Existing)

    requireError(try File.writeAllText(fileName, "😀", encoding: .Windows1252), InvalidFormatError)
    Swag.require((expect File.readAllText(fileName)) == Existing)

    // A truncated rune after complete ASCII blocks must fail before opening the destination.
    const PrefixSize = 64 * 1024 + 1
    var input: [PrefixSize + 2] u8
    Slice.fill(input[0 until PrefixSize], 'a'_u8)

    input[PrefixSize]     = 0xF0
    input[PrefixSize + 1] = 0x9F
    let malformed = cast(string, input[0 to])
    for encoding in [Text.Encoding.Utf8, .Utf16Le, .Utf16Be, .Utf32Le, .Utf32Be]
    {
        for includeBom in [false, true] where includeBom or encoding == .Utf8
        {
            requireError(try File.writeAllText(fileName, malformed, encoding: encoding, includeBom: includeBom), InvalidFormatError)
            let written = expect File.readAllBytes(fileName)
            Swag.require(Slice.equals(written.toSlice(), cast([..] const u8, Existing)))
        }
    }
}

#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_read_encoded_text.tmp")
    defer discard catch File.delete(fileName)

    discard expect File.writeAllText(fileName, "A€", encoding: .Utf16Be, includeBom: true)
    Swag.require((expect File.readAllText(fileName, encoding: .Utf16Be)) == "A€")

    discard expect File.writeAllText(fileName, "café €", encoding: .Windows1252)
    Swag.require((expect File.readAllText(fileName, encoding: .Windows1252)) == "café €")
}

#test
{
    let missing = CoreTests.makeFilesystemTestPath("core_file_read_encoded_missing.tmp")
    requireError(try File.readAllText(missing, encoding: .Utf16Be), Errors.FileNotFoundError)
}

func requireWholeFileText(value: *const String, expected: string)
{
    Swag.require(Slice.equals(value.toSlice(), expected))
    let buffer = value.buffer
    Swag.require(buffer and value.capacity > value.length)
    #[Swag.Trusted("The capacity is above the length as checked above, so the byte that follows the text is allocated")]
    {
        Swag.require(buffer[value.length] == 0)
    }
}

// Whole UTF-8 reads skip a leading mark and own terminated text across storage boundaries.
#test
{
    func requireOwnedText(value: *const String, expected: string)
    {
        requireWholeFileText(value, expected)
        var copied: String = deref value
        requireWholeFileText(ref copied, expected)
        Swag.require(copied.buffer != value.buffer)

        let copiedAddress = cast(u64, copied.buffer)
        var moved: String
        moved = #move copied
        requireWholeFileText(ref moved, expected)
        if moved.capacity <= StringSmallSize
        {
            Swag.require(cast(u64, moved.buffer) != copiedAddress)
        }
    }

    const Bom = "\uFEFF"
    let fileName = CoreTests.makeFilesystemTestPath("core_file_whole_utf8_text.tmp")
    defer discard catch File.delete(fileName)
    for input in ["", Bom]
    {
        discard expect File.writeAllText(fileName, input)
        let strict     = expect File.readAllText(fileName)
        let permissive = expect File.readAllText(fileName, encoding: .Utf8)
        Swag.require(strict.isEmpty() and permissive.isEmpty())
    }

    const LargeSize = 64 * 1024 + 2_u64
    const Tail      = "\x00\U0001F642!"
    let pattern = cast([..] const u8, "aB9\r\nz?")
    var prefix: Array!{u8}
    prefix.resize(LargeSize - Tail.count)
    for index in prefix.count
    {
        prefix[index] = pattern[index % pattern.count]
    }

    // Poison allocated buffers so a missing terminator cannot pass on fresh zeroed memory.
    const ScratchSize = 2 * 1024 * 1024_u64
    var scratch: Swag.ScratchAllocator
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
    for length in [Tail.count, StringSmallSize - 1, StringSmallSize, StringSmallSize + 1, LargeSize]
    {
        let expected = String.join(cast(string, prefix.toSlice()[until length - Tail.count]), Tail)
        for includeBom in [false, true]
        {
            let input = String.join(includeBom ? Bom : "", expected)
            discard expect File.writeAllText(fileName, input)
            Memory.withAllocator(allocator)
            {
                let strict     = expect File.readAllText(fileName)
                let permissive = expect File.readAllText(fileName, encoding: .Utf8)
                requireOwnedText(ref strict, expected)
                requireOwnedText(ref permissive, expected)
            }
        }
    }
}

// The implicit UTF-8 read rejects a truncated rune; explicit UTF-8 replaces each invalid byte.
#test
{
    const Content = "left\x00\U0001F642"
    let fileName = CoreTests.makeFilesystemTestPath("core_file_truncated_utf8_text.tmp")
    defer discard catch File.delete(fileName)

    var input: ConcatBuffer
    input.addBytes("\uFEFF")
    input.addBytes(Content)
    input.addBytes([0xF0_u8, 0x9F, 0x99])
    discard expect File.writeAllBytes(fileName, input)

    requireError(try File.readAllText(fileName), InvalidFormatError)
    let repaired = expect File.readAllText(fileName, encoding: .Utf8)
    let expected = String.join(Content, "\uFFFD\uFFFD\uFFFD")
    requireWholeFileText(ref repaired, expected)
}

// Both backends reject empty and unknown access or sharing flags.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_invalid_access.tmp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "data")

    requireError(try File.open(fileName, .Open, cast(File.FileAccess, 0), .Read), BadParameterError)
    requireError(try File.open(fileName, .Open, File.FileAccess.Read | cast(File.FileAccess, 4), .Read), BadParameterError)
    requireError(try File.open(fileName, .Open, .Read, .Read | cast(File.FileShare, 128)), BadParameterError)
}

// Invalid file modes fail without creating or changing a file.
#test
{
    let missing  = CoreTests.makeFilesystemTestPath("core_file_invalid_mode_missing.tmp")
    let existing = CoreTests.makeFilesystemTestPath("core_file_invalid_mode_existing.tmp")
    defer discard catch File.delete(missing)
    defer discard catch File.delete(existing)
    discard expect File.writeAllText(existing, "keep this content")

    var invalidMode:  File.FileMode
    var invalidBytes: [#sizeof(File.FileMode)] u8
    for index in invalidBytes.count
    {
        invalidBytes[index] = 0xFF
    }

    #[Swag.Trusted("The array has the size of the value that it overwrites, which the test gives only to a call that rejects it")]
    {
        Memory.copy(ref invalidMode, invalidBytes.buffer, invalidBytes.count)
    }

    requireError(try File.open(missing, invalidMode, .ReadWrite, .Zero), BadParameterError)
    Swag.require(not File.exists(missing))

    requireError(try File.open(existing, invalidMode, .ReadWrite, .Zero), BadParameterError)
    Swag.require((expect File.readAllText(existing)) == "keep this content")
}

// Create and Truncate reject read-only access before touching the path on both platforms.
#test
{
    let missing  = CoreTests.makeFilesystemTestPath("core_file_read_only_create.tmp")
    let existing = CoreTests.makeFilesystemTestPath("core_file_read_only_truncate.tmp")
    defer discard catch File.delete(missing)
    defer discard catch File.delete(existing)
    discard expect File.writeAllText(existing, "keep this content")

    for mode in [File.FileMode.Create, .Truncate]
    {
        requireError(try File.open(missing, mode, .Read, .Zero), BadParameterError)
        Swag.require(not File.exists(missing))

        requireError(try File.open(existing, mode, .Read, .Zero), BadParameterError)
        Swag.require((expect File.readAllText(existing)) == "keep this content")
    }
}

// CreateNew and OpenOrCreate can create a file through a read-only handle.
#test
{
    let createNewPath    = CoreTests.makeFilesystemTestPath("core_file_read_only_create_new.tmp")
    let openOrCreatePath = CoreTests.makeFilesystemTestPath("core_file_read_only_open_or_create.tmp")
    defer discard catch File.delete(createNewPath)
    defer discard catch File.delete(openOrCreatePath)

    var createNew = expect File.open(createNewPath, .CreateNew, .Read, .Zero)
    createNew.close()
    Swag.require(File.exists(createNewPath))

    var openOrCreate = expect File.open(openOrCreatePath, .OpenOrCreate, .Read, .Zero)
    openOrCreate.close()
    Swag.require(File.exists(openOrCreatePath))
}

// Live readers leave no idle handle and follow replacements without losing their cursor.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_live.tmp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "first line\nsecond line\n")
    var stream = expect File.openReadLive(fileName)
    let first  = expect stream.readUtf8Chunk(6)
    Swag.require(first == "first " and expect stream.position() == 6)

    discard expect File.writeAllText(fileName, "other replacement\n")
    let next = expect stream.readUtf8Chunk(11)
    Swag.require(next == "replacement")
    expect stream.seek(.End, cast #bit (u64, -1_s64))
    let ending = expect stream.readUtf8Chunk(4)
    Swag.require(ending == "\n")

    let replacement = CoreTests.makeFilesystemTestPath("core_file_live_replacement.tmp")
    discard expect File.writeAllText(replacement, "new")
    defer discard catch File.delete(replacement)
    expect File.move(fileName, replacement)
    Swag.require(expect stream.size() == 3)
    expect stream.seek(.Begin, 0)
    let replaced = expect stream.readUtf8Chunk(4)
    Swag.require(replaced == "new")
    expect File.delete(fileName)
    requireError(try stream.size())
    Swag.require(stream.isOpen())
    stream.close()
    stream.close()
    Swag.require(not stream.isOpen())
}

// Positioned live reads follow the path while maintaining their absolute byte offset.
#test
{
    let fileName    = CoreTests.makeFilesystemTestPath("core_file_live_exact_at.tmp")
    let replacement = CoreTests.makeFilesystemTestPath("core_file_live_exact_at_replacement.tmp")
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(replacement)
    discard expect File.writeAllBytes(fileName, cast([..] const u8, "0123456789"))
    var stream = expect File.openReadLive(fileName)

    var bytes: [3] u8
    Swag.require(expect stream.readExactAt(6, bytes))
    Swag.require(cast(string, bytes) == "678" and expect stream.position() == 9)
    Swag.require(expect stream.readExactAt(1, bytes))
    Swag.require(cast(string, bytes) == "123" and expect stream.position() == 4)

    expect stream.seek(.Begin, 6)
    Swag.require(expect stream.position() == 6)
    expect stream.seek(.Current, cast #bit (u64, -2_s64))
    Swag.require(expect stream.position() == 4)
    expect stream.seek(.End, cast #bit (u64, -3_s64))
    Swag.require(expect stream.position() == 7)

    requireError(try stream.seek(.Current, cast #bit (u64, -8_s64)))
    Swag.require(expect stream.position() == 7)

    bytes = [0xA5, 0xA5, 0xA5]
    Swag.require(not (expect stream.readExactAt(8, bytes)))
    Swag.require(Slice.equals(bytes, ['8'_u8, '9'_u8, 0xA5_u8]))
    Swag.require(expect stream.position() == 10)
    Swag.require(expect stream.readExactAt(2, bytes[until 0]))
    Swag.require(expect stream.position() == 2)

    discard expect File.writeAllBytes(replacement, cast([..] const u8, "abcdefghijk"))
    expect File.move(fileName, replacement)
    Swag.require(expect stream.readExact(bytes))
    Swag.require(cast(string, bytes) == "cde" and expect stream.position() == 5)
    Swag.require(expect stream.readExactAt(0, bytes))
    Swag.require(cast(string, bytes) == "abc" and expect stream.position() == 3)
}

#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_append_existing.tmp")

    discard expect File.writeAllBytes(fileName, ['a'_u8, 'b'_u8])
    scope
    {
        var stream = expect File.open(fileName, File.FileMode.Append, File.FileAccess.Write, File.FileShare.Zero)
        discard expect stream.write("cd")
        stream.close()
    }

    scope
    {
        let content = expect File.readAllBytes(fileName)
        Swag.require(Slice.equals(content.toSlice(), ['a'_u8, 'b'_u8, 'c'_u8, 'd'_u8]))
    }

    discard expect File.delete(fileName)
}

#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_random_access.tmp")
    defer discard catch File.delete(fileName)

    var stream = expect File.open(fileName, File.FileMode.CreateNew, File.FileAccess.ReadWrite, File.FileShare.Read)
    expect stream.resize(32)
    Swag.require(expect stream.size() == 32)
    Swag.require(expect stream.position() == 0)

    let payload: [5] u8 = [1, 3, 5, 7, 9]
    expect stream.writeAllAt(11, payload)
    expect stream.flush()
    Swag.require(expect stream.position() == 16)

    var recovered: [5] u8
    Swag.require(expect stream.readExactAt(11, recovered))
    Swag.require(Slice.equals(recovered, payload))
    Swag.require(expect stream.position() == 16)

    var beyond: [17] u8
    Swag.require(not (expect stream.readExactAt(16, beyond)))

    expect stream.seek(.Begin, 8)
    expect stream.resize(12)
    Swag.require(expect stream.position() == 8)
    expect stream.resize(4)
    Swag.require(expect stream.position() == 4)
    Swag.require(expect stream.size() == 4)
    stream.close()
}

#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_utf8_chunks.tmp")
    defer discard catch File.delete(fileName)

    let content = "abcé◆xyz"
    discard expect File.writeAllText(fileName, content)

    var stream = expect File.openRead(fileName)

    var recovered: String
    for
    {
        let chunk = expect stream.readUtf8Chunk(4)
        if chunk.isEmpty()
        {
            break
        }

        Swag.require(chunk.count <= 4)
        Swag.require(Utf8.isValid(chunk.toSlice()))
        recovered += chunk
    }

    Swag.require(recovered == content)
}

#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_invalid_utf8_chunk.tmp")
    defer discard catch File.delete(fileName)

    discard expect File.writeAllBytes(fileName, ['a'_u8, 0xFF_u8, 'b'_u8])
    var stream = expect File.openRead(fileName)

    Swag.require((expect stream.readUtf8Chunk(16)) == "a")
    requireError(try stream.readUtf8Chunk(16), Errors.InvalidFormatError)
    Swag.require(expect stream.position() == 1)
}

// UTF-8 chunks own their bytes after a boundary split, later reads, and close.
#test
{
    const Limit = 16 * 1024_u64
    const Runes = ["é", "◆", "😀"]
    let fileName = CoreTests.makeFilesystemTestPath("core_file_utf8_owned_chunks.tmp")
    defer discard catch File.delete(fileName)

    var ascii: Array!{u8}
    ascii.resize(Limit)
    var fixture:  ConcatBuffer
    var expected: Array!{String}
    var leading = ""
    for nextRune, index in Runes
    {
        // The limit includes the first one, two, then three bytes of the next rune.
        var chunk = String.from(leading)
        ascii.fill(cast(u8, ('a'_u64 + index)))
        let asciiCount = Limit - index - 1 - chunk.count
        chunk.append(cast(string, ascii.toSlice()[until asciiCount]))
        fixture.addBytes(chunk.toSlice())
        expected.add(#move chunk)
        leading = nextRune
    }

    var expectedTail = String.from(leading)
    expectedTail.append("end")
    fixture.addBytes(expectedTail.toSlice())
    const Malformed: [4] u8 = [0xF0, 0x9F, 'X', 0x80]
    fixture.addBytes(Malformed)
    discard expect File.writeAllBytes(fileName, fixture)

    var stream   = expect File.openRead(fileName)
    var kept: Array!{String}
    var position = 0_u64
    for chunk in expected
    {
        var actual = expect stream.readUtf8Chunk(Limit)
        kept.add(#move actual)
        position += chunk.count
        Swag.require(expect stream.position() == position)
    }

    // The full read cannot trim four invalid bytes. A smaller limit can trim three.
    requireError(try stream.readUtf8Chunk(Limit), InvalidFormatError)
    Swag.require(expect stream.position() == position)

    let tail      = expect stream.readUtf8Chunk(expectedTail.count + Malformed.count - 1)
    let lastValid = position + expectedTail.count
    Swag.require(expect stream.position() == lastValid)
    requireError(try stream.readUtf8Chunk(Limit), InvalidFormatError)
    Swag.require(expect stream.position() == lastValid)
    stream.close()

    for chunk, index in kept
    {
        Swag.require(chunk == expected[index])
        #[Swag.Trusted("The capacity is above the length in this expression, so the byte that follows the text is allocated")]
        {
            Swag.require(chunk.capacity > chunk.count and chunk.storage()[chunk.count] == 0)
        }
    }

    Swag.require(tail == expectedTail)
    #[Swag.Trusted("The capacity is above the length in this expression, so the byte that follows the text is allocated")]
    {
        Swag.require(tail.capacity > tail.count and tail.storage()[tail.count] == 0)
    }
}

// Text chunks reject a buffer too small for one complete UTF-8 rune before moving the cursor.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_small_text_chunk.tmp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "text")

    var stream = expect File.openRead(fileName)
    requireError(try stream.readUtf8Chunk(3), BadParameterError)
    Swag.require(expect stream.position() == 0)

    requireError(try stream.readTextChunk(3, .Utf16Le), BadParameterError)
    Swag.require(expect stream.position() == 0)
}

// Offsets are 64-bit all the way down to the platform call. Everything from 2 GB upward has bit 31
// set, which a 32-bit signed distance cannot carry, so these are the offsets a container-sized file
// actually lives at. Seeking never allocates a byte, so the file stays empty throughout.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_large_offset.tmp")
    defer discard catch File.delete(fileName)

    var stream = expect File.open(fileName, File.FileMode.CreateNew, File.FileAccess.ReadWrite, File.FileShare.Read)

    let offsets: [4] u64 = [0x7FFF_FFFF, 0x8000_0000, 0x1_0000_0000, 0x3_1234_5678]
    for offset in offsets
    {
        expect stream.seek(.Begin, offset)
        Swag.require(expect stream.position() == offset)
    }

    expect stream.seek(.Begin, 0x8000_0000)
    expect stream.skip(0x8000_0000)
    Swag.require(expect stream.position() == 0x1_0000_0000)
    Swag.require(expect stream.size() == 0)

    let previousPosition = expect stream.position()
    requireError(try stream.skip(Swag.U64.Max), BadParameterError)
    Swag.require(expect stream.position() == previousPosition)
}

#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_append_create.tmp")

    var stream = expect File.open(fileName, File.FileMode.Append, File.FileAccess.Write, File.FileShare.Zero)
    discard expect stream.write("xy")
    stream.close()

    let content = expect File.readAllBytes(fileName)
    Swag.require(Slice.equals(content.toSlice(), ['x'_u8, 'y'_u8]))

    discard expect File.delete(fileName)
}

// Touching a missing path reports that it is absent and does not create it.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_touch_missing.tmp")
    Swag.require(not File.exists(fileName))

    requireError(try File.touch(fileName), Errors.FileNotFoundError)
    Swag.require(not File.exists(fileName))
}

// OpenOrCreate preserves an existing file, while Truncate empties it.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_open_or_create.tmp")
    defer discard catch File.delete(fileName)

    let content: [4] u8 = ['k', 'e', 'e', 'p']
    scope
    {
        var stream = expect File.open(fileName, .OpenOrCreate, .ReadWrite, .Read)
        expect stream.writeAll(content)
    }

    scope
    {
        var stream = expect File.open(fileName, .OpenOrCreate, .ReadWrite, .Read)
        Swag.require(expect stream.size() == 4)
    }

    scope
    {
        var stream = expect File.open(fileName, .Truncate, .ReadWrite, .Read)
        Swag.require(expect stream.size() == 0)
    }
}

#test
{
    let source = CoreTests.makeFilesystemTestPath("core_file_move_source.tmp")
    let target = CoreTests.makeFilesystemTestPath("core_file_move_target.tmp")

    defer
    {
        if File.exists(source.toString())
        {
            discard catch File.delete(source.toString())
        }

        if File.exists(target.toString())
        {
            discard catch File.delete(target.toString())
        }
    }

    discard expect File.writeAllText(source.toString(), "moved")
    expect File.move(target.toString(), source.toString())

    Swag.require(not File.exists(source.toString()))
    Swag.require(File.exists(target.toString()))
    Swag.require((expect File.readAllText(target.toString())) == "moved")

    discard expect File.writeAllText(source.toString(), "again")
    requireError(try File.move(target.toString(), source.toString(), replace: false))
    Swag.require((expect File.readAllText(source.toString())) == "again")
    Swag.require((expect File.readAllText(target.toString())) == "moved")

    expect File.move(target.toString(), source.toString())
    Swag.require((expect File.readAllText(target.toString())) == "again")
}

// Whole-file reads accept an exact byte limit and reject a smaller one.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_read_limit.tmp")
    defer discard catch File.delete(fileName)

    const Bytes: [5] u8 = [0xA3, 0, 0x11, 0xFF, 0x62]
    expect File.writeAllBytes(fileName, Bytes)
    let bytes = expect File.readAllBytes(fileName, maxBytes: Bytes.count)
    Swag.require(Slice.equals(bytes.toSlice(), Bytes))

    requireError(try File.readAllBytes(fileName, maxBytes: Bytes.count - 1), OverflowError)
}

// Whole-file writes preserve the order of more buckets than one Linux writev call accepts.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_write_many_buckets.tmp")
    defer discard catch File.delete(fileName)

    const BucketSize  = 8_u64
    const BucketCount = 1027_u64
    var expected: [BucketSize * BucketCount - 3] u8
    for ref value, index in expected
    {
        let bucket = index / BucketSize
        deref value = Math.byteAt(bucket, index % 2) ^ cast(u8, index % BucketSize)
    }

    var buffer: ConcatBuffer
    buffer.setBucketSize(BucketSize)
    buffer.addBytes(expected, contiguous: false)
    var bucketCount = 0_u64
    for _ in buffer
    {
        bucketCount += 1
    }

    Swag.require(bucketCount == BucketCount)
    let written = expect File.writeAllBytes(fileName, buffer)
    Swag.require(written == expected.count)
    let actual = expect File.readAllBytes(fileName)
    Swag.require(Slice.equals(actual.toSlice(), expected))
}

// Empty files and empty buffers need no absent pointer at the I/O boundary.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_empty.tmp")
    defer discard catch File.delete(fileName)
    var empty: Array!{u8}
    let written = expect File.writeAllBytes(fileName, empty.toSlice())
    Swag.require(written == 0)
    let bytes = expect File.readAllBytes(fileName, maxBytes: 0)
    Swag.require(bytes.isEmpty())

    var stream = expect File.open(fileName, .Open, .ReadWrite, .Read)
    var guard  = [0xA5_u8]
    let read   = expect stream.read(guard[until 0])
    let write  = expect stream.write(guard[until 0])
    Swag.require(read == 0 and write == 0 and guard[0] == 0xA5)
    Swag.require(expect stream.position() == 0)
}

// Creation modes enforce the write sandbox even when the requested handle is read-only.
#test
{
    if not Env.isSandboxed()
    {
        return
    }

    let directory = Path.combine(Env.realSpecialDirectory(.Temp).toString(), Format.toString("swag-open-mode-%", Guid64.random()))
    let fileName  = Path.combine(directory.toString(), "read-only-create.tmp")
    requireError(try File.open(fileName.toString(), .Create, .Read, .Read), Errors.SandboxError)
    Swag.require(not File.exists(fileName.toString()))
}

// Duplicate replaces an existing destination with the source bytes.
#test
{
    let source = CoreTests.makeFilesystemTestPath("core_file_duplicate_source.tmp")
    let target = CoreTests.makeFilesystemTestPath("core_file_duplicate_target.tmp")
    defer discard catch File.delete(source)
    defer discard catch File.delete(target)

    discard expect File.writeAllBytes(source, ['s'_u8, 0, 'r'_u8, 'c'_u8])
    discard expect File.writeAllText(target, "old destination")

    expect File.duplicate(target, source)

    let content = expect File.readAllBytes(target)
    Swag.require(Slice.equals(content.toSlice(), ['s'_u8, 0, 'r'_u8, 'c'_u8]))
}

// The system stops at the first zero of a path: a name with one must not reach the file that the text before it names.
#test
{
    let path = CoreTests.makeFilesystemTestPath("core_file_zero_in_name")
    defer if File.exists(path)
    {
        expect File.delete(path)
    }

    expect File.writeAllText(path, "kept")
    let mode  = (expect File.info(path)).attributes
    let wrong = Format.toString("%\0suffix", path)
    let other = Format.toString("%.other", path)
    Swag.require(not File.exists(wrong))
    Swag.require(not Directory.exists(wrong))
    requireError(try File.delete(wrong), InvalidFileNameError)
    requireError(try File.touch(wrong), InvalidFileNameError)
    requireError(try File.info(wrong), InvalidFileNameError)
    requireError(try File.attributes(wrong), InvalidFileNameError)
    requireError(try File.readAllText(wrong), InvalidFileNameError)
    requireError(try File.writeAllText(wrong, "lost"), InvalidFileNameError)
    requireError(try File.move(other, wrong), InvalidFileNameError)
    requireError(try File.move(wrong, path), InvalidFileNameError)
    requireError(try Directory.create(wrong), InvalidFileNameError)
    requireError(try Directory.setCurrentPath(wrong), InvalidFileNameError)
    requireError(try Path.absolute(wrong), InvalidFileNameError)
    if #os == Swag.TargetOs.Linux
    {
        requireError(try File.makeExecutable(wrong), InvalidFileNameError)
    }

    Swag.require((expect File.info(path)).attributes == mode)
    Swag.require((expect File.readAllText(path)) == "kept")
}

// Writes borrowed spans in order across native batches, including empty spans and a final partial batch.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_file_spans.tmp")
    defer discard catch File.delete(fileName)

    var bytes: [193] u8
    for ref value, index in bytes
    {
        deref value = cast(u8, index)
    }

    var spans: Array!{#type [..] const u8}
    for index in bytes.count
    {
        spans.add(bytes[index until index + 1])
        spans.add("")
    }

    expect File.writeAllSpans(fileName, spans.toSlice())
    let saved = expect File.readAllBytes(fileName)
    Swag.require(Slice.equals(saved.toSlice(), bytes))
    expect File.writeAllSpans(fileName, [])
    Swag.require((expect File.readAllBytes(fileName)).isEmpty())
}
