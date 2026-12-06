#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core.Errors

// Patching a small pending container header must not force a positional file write or flush.
#test
{
    let path = CoreTests.makeFilesystemTestPath("bytesink_pending_patch.bin")
    defer discard catch File.delete(path)
    var sink = expect ByteSink.createFile(path)
    expect sink.writeText("header payload")
    expect sink.patch(0, cast([..] const u8, "HEADER"))
    Swag.require(sink.pendingCount == 14 and expect sink.stream.size() == 0)
    Swag.require(sink.position() == 14)
    expect sink.writeText(" tail")
    expect sink.close()
    Swag.require(expect File.readAllText(path) == "HEADER payload tail")
}

// A patch spanning committed and pending bytes preserves the pending batch and append cursor.
#test
{
    let path = CoreTests.makeFilesystemTestPath("bytesink_straddling_patch.bin")
    defer discard catch File.delete(path)
    var sink = expect ByteSink.createFile(path)
    expect sink.writeText("old head")
    expect sink.flush()
    expect sink.writeText("new tail")
    expect sink.patch(4, cast([..] const u8, "HEADNEW"))
    Swag.require(sink.pendingCount == 8 and expect sink.stream.size() == 8)
    Swag.require(sink.position() == 16)
    expect sink.writeText(" end")
    expect sink.close()
    Swag.require(expect File.readAllText(path) == "old HEADNEW tail end")
}

// Returns a payload larger than the write window, filled with a pattern a misplaced write breaks.
func sinkLargePayload()->Array!{u8}
{
    var result: #returntype
    result.resize(ByteSink.WindowSize + 321)
    for index in result.count
    {
        result[index] = cast(u8, ((index * 13 + 5) & 0xFF))
    }

    return result
}

// Writes one stream through `sink` and returns the bytes the stream must end up holding.
//
// Small pieces, typed values, a payload that bypasses the window, and two patches — one while
// the header still sits in the window, one after a large write forced it to the file — cover
// every path a container encoder takes.
func writeSinkStream(sink: *ByteSink)->Array!{u8}
{
    var expected: #returntype

    expect sink.writeText("RIFF")
    expected.add(cast([..] const u8, "RIFF"))
    let sizeField = sink.position()
    expect sink.writeLittleEndian(0_u32)
    expected.add([0_u8, 0, 0, 0])
    expect sink.writeBigEndian(0x1234_u16)
    expected.add([0x12_u8, 0x34])
    expect sink.writeBigEndian(-800_s16)
    expected.add([0xFC_u8, 0xE0])
    expect sink.writeLittleEndian(-100_s8)
    expected.add(0x9C_u8)
    expect sink.writeByte(0xEE)
    expected.add(0xEE_u8)

    // The patch lands while the header is still in the write window.
    const FirstPatch: [4] u8 = [9, 8, 7, 6]
    expect sink.patch(sizeField, FirstPatch)
    for value, index in FirstPatch
    {
        expected[sizeField + index] = value
    }

    Swag.require(sink.position() == 14)

    let payload = sinkLargePayload()
    expect sink.write(payload.toSlice())
    expected.add(payload.toSlice())
    Swag.require(sink.position() == expected.count)

    // The patch now lands in what the file already holds, and appending resumes after it.
    const SecondPatch: [4] u8 = [1, 2, 3, 4]
    expect sink.patch(sizeField, SecondPatch)
    for value, index in SecondPatch
    {
        expected[sizeField + index] = value
    }

    expect sink.writeText("END")
    expected.add(cast([..] const u8, "END"))
    Swag.require(sink.position() == expected.count)

    // A patch cannot reach past what was written, and an empty one changes nothing.
    const Overrun: [3] u8 = [0, 0, 0]
    var pastEndOutcome: Swag.Error
    discard catch sink.patch(expected.count - 2, Overrun) into pastEndOutcome
    let pastEnd = pastEndOutcome.value()
    Swag.require(pastEnd is BadParameterError)
    var none: Array!{u8}
    expect sink.patch(expected.count, none.toSlice())
    return expected
}

#[Swag.Safety(.Overflow, false)]
func writeByteSinkAtOverflowingPosition(sink: *ByteSink, bytes: [..] const u8) fail
{
    #assert(not #safety(Swag.SafetyWhat.Overflow))
    try sink.write(bytes)
}

// A file sink holds one window and produces exactly the stream that was written to it.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("bytesink_stream.bin")
    defer discard catch File.delete(fileName)

    var sink = expect ByteSink.createFile(fileName.toString())
    Swag.require(sink.path() == fileName.toString())
    let expected = writeSinkStream(ref sink)
    expect sink.close()
    expect sink.close()

    var closedWriteOutcome: Swag.Error
    discard catch sink.writeText("after close") into closedWriteOutcome
    Swag.require(closedWriteOutcome.value() is BadParameterError)

    var closedPatchOutcome: Swag.Error
    discard catch sink.patch(0, cast([..] const u8, "x")) into closedPatchOutcome
    Swag.require(closedPatchOutcome.value() is BadParameterError)

    var closedFlushOutcome: Swag.Error
    discard catch sink.flush() into closedFlushOutcome
    Swag.require(closedFlushOutcome.value() is BadParameterError)
    Swag.require(sink.position() == expected.count)

    let actual = expect File.readAllBytes(fileName)
    Swag.require(Slice.equals(actual.toSlice(), expected.toSlice()))
}

// Appending preserves the existing bytes, starts at their absolute offset, and can patch them.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("bytesink_append.bin")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "HEAD")

    var sink = expect ByteSink.openAppendFile(fileName.toString())
    Swag.require(sink.position() == 4)
    expect sink.writeText("BODY")
    expect sink.patch(0, cast([..] const u8, "SIZE"))
    Swag.require(sink.position() == 8)
    expect sink.writeText("END")
    expect sink.close()
    Swag.require((expect File.readAllText(fileName)) == "SIZEBODYEND")

    var missing: Swag.Error
    discard catch ByteSink.openAppendFile(CoreTests.makeFilesystemTestPath("bytesink-missing.bin").toString()) into missing
    Swag.require(missing.value() is FileNotFoundError)
}

// A memory sink appends after whatever its buffer already holds, and its offsets stay relative
// to the first byte it wrote, so the same encoder produces the same stream on both backings.
#test
{
    var buffer: ConcatBuffer
    buffer.addBytes(cast([..] const u8, "prefix"))

    var sink = ByteSink.createMemory(ref buffer)
    Swag.require(not (sink.path()).count)
    let expected = writeSinkStream(ref sink)
    expect sink.close()

    let actual = buffer.toArray()
    Swag.require(actual.count == 6 + expected.count)
    Swag.require(Slice.equals(actual.toSlice()[0 until 6], cast([..] const u8, "prefix")))
    Swag.require(Slice.equals(actual.toSlice()[6 until actual.count], expected.toSlice()))
}

// Direct generation appends after the borrowed buffer's prefix and supports stream-relative patches.
#test
{
    var buffer: ConcatBuffer
    buffer.addBytes("prefix ")
    var sink = ByteSink.createMemory(ref buffer)
    Swag.require(not expect sink.reserveMemory(0))
    expect sink.writeText("start ")
    let target = expect sink.reserveMemory(4)
    Swag.require(target and sink.position() == 10)
    Memory.copy(target, "BODY".buffer, 4)
    expect sink.patch(6, cast([..] const u8, "DM"))

    var overflow: Swag.Error
    discard catch sink.reserveMemory(Swag.U64.Max) into overflow
    Swag.require(overflow.value() is OverflowError and sink.position() == 10)
    expect sink.writeText(" end")
    expect sink.close()
    Swag.require(buffer.toString() == "prefix start DMDY end")

    var closed: Swag.Error
    discard catch sink.reserveMemory(1) into closed
    Swag.require(closed.value() is BadParameterError)
}

// A file sink reports that it has no memory reservation and accepts ordinary writes afterwards.
#test
{
    let path = CoreTests.makeFilesystemTestPath("bytesink_reserve_file.bin")
    defer discard catch File.delete(path)
    var sink = expect ByteSink.createFile(path)
    expect sink.writeText("prefix ")
    Swag.require(not expect sink.reserveMemory(4))
    Swag.require(sink.position() == 7)
    expect sink.writeText("body")
    expect sink.close()
    Swag.require((expect File.readAllText(path)) == "prefix body")
}

// An unrepresentable position fails before the memory sink changes its buffer or cursor.
#test
{
    var buffer: ConcatBuffer
    buffer.addBytes("prefix")

    var sink = ByteSink.createMemory(ref buffer)
    sink.written = Swag.U64.Max - 1

    var overflowOutcome: Swag.Error
    discard catch writeByteSinkAtOverflowingPosition(ref sink, [0xAA_u8, 0xBB]) into overflowOutcome
    Swag.require(overflowOutcome.value() is OverflowError)
    Swag.require(sink.position() == Swag.U64.Max - 1)
    Swag.require(buffer.toString() == "prefix")
}

// A struct is written as it is laid out, and a flush hands the window to the file without
// closing it, so writing goes on afterwards and the stream still ends up complete.
#test
{
    struct Header
    {
        tag:  u8
        size: u8
    }

    let fileName = CoreTests.makeFilesystemTestPath("bytesink_flush.bin")
    defer discard catch File.delete(fileName)

    var sink = expect ByteSink.createFile(fileName.toString())
    expect sink.writeNative(Header{7, 9})
    expect sink.flush()
    Swag.require(sink.position() == 2)
    expect sink.writeByte(3)
    expect sink.close()

    let actual = expect File.readAllBytes(fileName)
    Swag.require(Slice.equals(actual.toSlice(), [7_u8, 9, 3]))
}

struct ByteSinkShortPod!{Width: u64}
{
    bytes: [Width] u8
}

// Small native values preserve the same stream across memory buckets and a file window flush.
#test
{
    func writeInteger!{T}(sink: *ByteSink, expected: *Array!{u8}, value: T)
    {
        expect sink.writeNative(value)
        const Width = #sizeof(T)
        for index in Width
        {
            let byteIndex = BIG_ENDIAN ? Width - 1 - index : index
            expected.add(cast(u8, (cast(u64, value) >> (byteIndex * 8)) & 0xFF))
        }
    }

    func writePod!{Width: u64}(sink: *ByteSink, expected: *Array!{u8})
    {
        var value: ByteSinkShortPod!{Width}
        #assert(#sizeof(ByteSinkShortPod!{Width}) == Width)
        for ref byte, index in value.bytes
        {
            deref byte = cast(u8, (Width * 16 + index))
        }

        expect sink.writeNative(value)
        expected.add(value.bytes)
    }

    func writeSamples(sink: *ByteSink)->Array!{u8}
    {
        const Head:  [3] u8 = [0xA0, 0xA1, 0xA2]
        const Raw:   [7] u8 = [0xD0, 0xD1, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6]
        const Patch: [5] u8 = [0xE1, 0xE2, 0xE3, 0xE4, 0xE5]
        let start = sink.position()
        var expected: #returntype

        expect sink.write(Head)
        expected.add(Head)
        writeInteger(sink, ref expected, 0xB0_u8)
        writeInteger(sink, ref expected, 0x5678_u16)
        writeInteger(sink, ref expected, 0x1234_5678_u32)
        writeInteger(sink, ref expected, 0x0123_4567_89AB_CDEF_u64)

        let patchOffset = expected.count + 1
        expect sink.write(Raw)
        expected.add(Raw)
        writePod!{1}(sink, ref expected)
        writePod!{2}(sink, ref expected)
        writePod!{3}(sink, ref expected)
        writePod!{4}(sink, ref expected)
        writePod!{5}(sink, ref expected)
        writePod!{6}(sink, ref expected)
        writePod!{7}(sink, ref expected)
        writePod!{8}(sink, ref expected)

        Swag.require(sink.position() == start + expected.count)
        expect sink.patch(start + patchOffset, Patch)
        for byte, index in Patch
        {
            expected[patchOffset + index] = byte
        }

        Swag.require(sink.position() == start + expected.count)
        writeInteger(sink, ref expected, 0xF0_u8)
        Swag.require(sink.position() == start + expected.count)
        return expected
    }

    const Prefix = "pre"
    for bucketSize in [4_u64, 5, 8]
    {
        var buffer: ConcatBuffer
        buffer.setBucketSize(bucketSize)
        buffer.addBytes(Prefix)
        var sink     = ByteSink.createMemory(ref buffer)
        let expected = writeSamples(ref sink)
        expect sink.close()
        let actual = buffer.toArray()
        Swag.require(actual.count == Prefix.count + expected.count)
        Swag.require(Slice.equals(actual.toSlice()[until Prefix.count], Prefix))
        Swag.require(Slice.equals(actual.toSlice()[Prefix.count to], expected.toSlice()))
    }

    let path = CoreTests.makeFilesystemTestPath("bytesink_native_windows.bin")
    defer discard catch File.delete(path)
    let payload = sinkLargePayload()
    let prefix  = payload.toSlice()[until ByteSink.WindowSize - 5]
    var sink    = expect ByteSink.createFile(path)
    expect sink.write(prefix)
    Swag.require(sink.position() == prefix.count and expect sink.stream.size() == 0)
    let expected = writeSamples(ref sink)
    Swag.require(expect sink.stream.size() == ByteSink.WindowSize - 1)
    expect sink.flush()
    let size = prefix.count + expected.count
    Swag.require(sink.position() == size and expect sink.stream.size() == size)
    expect sink.close()
    let actual = expect File.readAllBytes(path)
    Swag.require(actual.count == size)
    Swag.require(Slice.equals(actual.toSlice()[until prefix.count], prefix))
    Swag.require(Slice.equals(actual.toSlice()[prefix.count to], expected.toSlice()))
}

// Native bytes must not serialize an owned String header whose pointer would outlive the call.
#test
{
    var buffer: ConcatBuffer
    buffer.addBytes("prefix")
    var sink = ByteSink.createMemory(ref buffer)
    let value: String = "owned string"

    var errorOutcome: Swag.Error
    discard catch sink.writeNative(value) into errorOutcome
    Swag.require(errorOutcome.value() is BadParameterError)
    Swag.require(sink.position() == 0)
    Swag.require(buffer.toString() == "prefix")
}

// A memory sink appends even when the caller previously moved its buffer cursor backwards.
#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("prefix")
    buffer.addBytes(" kept")
    buffer.setPosition({})
    buffer.advance(2)

    var sink = ByteSink.createMemory(ref buffer)
    expect sink.writeText("data")
    expect sink.patch(1, cast([..] const u8, "XY"))
    expect sink.writeByte('!'_u8)
    expect sink.close()
    expect sink.close()
    Swag.require(buffer.toString() == "prefix keptdXYa!")
    Swag.require(sink.position() == 5)

    var closedWriteOutcome: Swag.Error
    discard catch sink.writeText("after close") into closedWriteOutcome
    Swag.require(closedWriteOutcome.value() is BadParameterError)

    var closedPatchOutcome: Swag.Error
    discard catch sink.patch(0, cast([..] const u8, "x")) into closedPatchOutcome
    Swag.require(closedPatchOutcome.value() is BadParameterError)

    var closedFlushOutcome: Swag.Error
    discard catch sink.flush() into closedFlushOutcome
    Swag.require(closedFlushOutcome.value() is BadParameterError)
    Swag.require(buffer.toString() == "prefix keptdXYa!")
}
