#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

#test
{
    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeNative!{u8}(0xA5)
    writer.writeNative!{u32}(0x1234_5678)

    var reader = ByteStream.openRead(bytes.toSlice())
    reader.setPosition(1)
    Swag.require((expect reader.readNative!{u32}()) == 0x1234_5678)
}

// Even a zeroed layout that would describe an empty String is not a native value.
#test
{
    var input: [#sizeof(String) + 1] u8
    var reader = ByteStream.openRead(input)
    reader.setPosition(1)

    var outcome: Swag.Error
    discard catch reader.readNative!{String}() into outcome
    Swag.require(outcome.value() is Errors.BadParameterError)
    Swag.require(reader.position() == 1 and not reader.isEof())
}

#test
{
    let input = [0x10_u8, 0x20, 0x30, 0x40]

    var stream = ByteStream.openRead(input)
    Swag.require(stream.length() == 4)
    Swag.require(stream.position() == 0)
    Swag.require(not stream.isEof())
    Swag.require(stream.peekU8() == 0x10)
    Swag.require(stream.readU8() == 0x10)
    Swag.require(stream.position() == 1)
    Swag.require(stream.peekU8() == 0x20)
    Swag.require(Slice.equals(stream.remainingBytes(), [0x20, 0x30, 0x40]))
    Swag.require(stream.remainingString() == "\x20\x30\x40")

    stream.advance(2)
    Swag.require(stream.position() == 3)
    Swag.require(not stream.isEof())
    Swag.require(stream.readU8() == 0x40)
    Swag.require(stream.position() == 4)
    Swag.require(stream.isEof())
    Swag.require(stream.peekU8() == 0)
}

#test
{
    var bytes: Array!{u8}
    var stream = ByteStream.openRead(bytes.toSlice())

    Swag.require(stream.remainingBytes().count == 0)
    Swag.require(stream.remainingString().count == 0)
}

#test
{
    var buffer: Array!{u8}
    var stream = ByteStream.openWrite(ref buffer)
    stream.writeBytes([0xAB, 0xCD, 0xEF])

    Swag.require(stream.length() == 3)
    Swag.require(stream.position() == 3)
    Swag.require(Slice.equals(buffer.toSlice(), [0xAB, 0xCD, 0xEF]))

    stream.setPosition(0)
    Swag.require(not stream.isEof())
    Swag.require(stream.peekU8() == 0xAB)
    Swag.require(stream.readU8() == 0xAB)
    Swag.require(Slice.equals(stream.remainingBytes(), [0xCD, 0xEF]))
}

#test
{
    var buffer: Array!{u8}
    buffer.reserve(4)
    buffer.add([10_u8, 20, 30, 40])

    var stream = ByteStream.openWrite(ref buffer)
    stream.setPosition(1)
    stream.writeBytes(buffer[0 until 3])
    Swag.require(Slice.equals(buffer.toSlice(), [10, 10, 20, 30]))

    stream.setPosition(4)
    stream.writeBytes(buffer.toSlice())
    Swag.require(Slice.equals(buffer.toSlice(), [10, 10, 20, 30, 10, 10, 20, 30]))
}

#test
{
    var buffer: Array!{u8}
    buffer.reserve(8)
    buffer.add([0x41_u8, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48])
    let value = Swag.makeString(buffer.buffer, buffer.count)

    var stream = ByteStream.openWrite(ref buffer)
    stream.writeSizedString(value)

    let expected: [12] u8 = [8, 0, 0, 0, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48]
    Swag.require(Slice.equals(buffer.toSlice(), expected))
}

// The length prefix must not overwrite a borrowed string before its payload is copied.
#test
{
    var buffer: Array!{u8}
    buffer.add([0xA5_u8, 0x11, 0x41, 0x42, 0x43, 0x55, 0x66, 0x77, 0xB8])
    let storage = buffer.storage()
    let value   = Swag.makeString(storage + 2, 3)

    var writer = ByteStream.openWrite(ref buffer)
    writer.setPosition(1)
    writer.writeSizedString(value)

    let expected: [9] u8 = [0xA5, 3, 0, 0, 0, 0x41, 0x42, 0x43, 0xB8]
    Swag.require(buffer.storage() == storage)
    Swag.require(Slice.equals(buffer.toSlice(), expected))
    Swag.require(writer.position() == 8)
}

// Varints preserve mixed payload bits and report a truncated continuation at the end.
#test
{
    var buffer: Array!{u8}
    var writer = ByteStream.openWrite(ref buffer)
    let values: [7] u64 = [0, 1, 127, 128, 300, 0xFFFFFFFF, Swag.U64.Max]
    for v in values
    {
        writer.writeVarint(v)
    }

    var reader = ByteStream.openRead(buffer.toSlice())
    for v in values
    {
        Swag.require((expect reader.readVarint()) == v)
    }

    // Like readNative, readVarint advances the cursor without setting the EOF flag.
    Swag.require(reader.position() == buffer.count and not reader.isEof())

    // The one- and three-byte fixtures have fixed wire bytes.
    var small: Array!{u8}
    var sw = ByteStream.openWrite(ref small)
    sw.writeVarint(0x45)
    sw.writeVarint(624485)
    Swag.require(Slice.equals(small.toSlice(), [0x45, 0xE5, 0x8E, 0x26]))
    var single = ByteStream.openRead(small[until 1])
    Swag.require(expect single.readVarint() == 0x45)
    Swag.require(single.position() == 1 and not single.isEof())

    const Truncated: [3] u8 = [0x45, 0x80, 0x80]
    var truncated = ByteStream.openRead(Truncated)
    truncated.setPosition(1)
    var failure: Swag.Error
    discard catch truncated.readVarint() into failure
    Swag.require(failure.value() is Errors.OverflowError)
    Swag.require(truncated.position() == Truncated.count)
}

// Check the smallest and largest encodable values at every width, including all 64 bits.
#test
{
    var buffer:  Array!{u8}
    var writer = ByteStream.openWrite(ref buffer)
    var tagBin:  Serialization.Write.TagBin
    var encoded: ConcatBuffer
    encoded.setBucketSize(4)
    for widthIndex in 10
    {
        let width   = widthIndex + 1
        let minimum = widthIndex ? 1_u64 << (widthIndex * 7) : 0_u64
        let maximum = width == 10 ? Swag.U64.Max : (1_u64 << (width * 7)) - 1
        let first   = writer.position()
        writer.writeVarint(minimum)
        let second = writer.position()
        writer.writeVarint(maximum)
        let end = writer.position()
        tagBin.writeVarintTo(ref encoded, minimum)
        tagBin.writeVarintTo(ref encoded, maximum)
        Swag.require(second - first == width and end - second == width)

        for index in widthIndex
        {
            Swag.require(buffer[first + index] == 0x80 and buffer[second + index] == 0xFF)
        }

        let minimumLast = widthIndex ? 0x01_u8 : 0
        let maximumLast = width == 10 ? 0x01_u8 : 0x7F
        Swag.require(buffer[second - 1] == minimumLast and buffer[end - 1] == maximumLast)

        var reader = ByteStream.openRead(buffer.toSlice())
        reader.setPosition(first)
        let decodedMinimum = expect reader.readVarint()
        Swag.require(decodedMinimum == minimum and reader.position() == second)
        let decodedMaximum = expect reader.readVarint()
        Swag.require(decodedMaximum == maximum and reader.position() == end)
    }

    Swag.require(writer.position() == buffer.count)
    let tagBinBytes = encoded.toArray()
    Swag.require(Slice.equals(tagBinBytes.toSlice(), buffer.toSlice()))
}

// Writing a varint across existing buckets preserves their other bytes and saved positions.
#test
{
    var tagBin: Serialization.Write.TagBin
    var output: ConcatBuffer
    output.setBucketSize(4)
    output.addBytes("ABCDEFGH", contiguous: false)
    let ending = output.position()

    output.setPosition(ConcatBufferPosition{})
    output.advance(3)
    tagBin.writeVarintTo(ref output, 624485)
    Swag.require(ConcatBuffer.offsetOf(output.position()) == 6)

    let bytes = output.toArray()
    Swag.require(Slice.equals(bytes.toSlice(), [65, 66, 67, 0xE5, 0x8E, 0x26, 71, 72]))
    output.setPosition(ending)
    Swag.require(ConcatBuffer.offsetOf(output.position()) == 8)
}

// An invalid tenth byte must leave the following value unread.
#test
{
    for invalidLastByte in [0x02_u8, 0x80, 0x81, 0xFF]
    {
        var invalidEncoding: [11] u8
        for index in 9
        {
            invalidEncoding[index] = 0xFF
        }

        invalidEncoding[9]  = invalidLastByte
        invalidEncoding[10] = 0x45

        var invalidReader = ByteStream.openRead(invalidEncoding)
        var overflowOutcome: Swag.Error
        discard catch invalidReader.readVarint() into overflowOutcome
        Swag.require(overflowOutcome.value() is Errors.OverflowError)
        Swag.require(invalidReader.position() == 10)
        let following = expect invalidReader.readVarint()
        Swag.require(following == 0x45 and invalidReader.position() == invalidEncoding.count)
    }
}

#test
{
    var buffer: Array!{u8}
    var writer = ByteStream.openWrite(ref buffer)
    writer.writeLittleEndian(0x1234_u16)
    writer.writeLittleEndian(0xAABBCCDD_u32)
    writer.writeBigEndian(0xAABBCCDD_u32)

    // The bytes must be the declared order, not the host's.
    Swag.require(Slice.equals(buffer.toSlice(), [0x34, 0x12, 0xDD, 0xCC, 0xBB, 0xAA, 0xAA, 0xBB, 0xCC, 0xDD]))

    var reader = ByteStream.openRead(buffer.toSlice())
    Swag.require(expect reader.readLittleEndian!{u16}() == 0x1234)
    Swag.require(expect reader.readLittleEndian!{u32}() == 0xAABBCCDD)
    Swag.require(expect reader.readBigEndian!{u32}() == 0xAABBCCDD)
    Swag.require(reader.position() == 10)
}

// A signed field is written and read with its exact bit pattern, and a single byte carries
// no byte order at all.
#test
{
    var buffer: Array!{u8}
    var writer = ByteStream.openWrite(ref buffer)
    writer.writeBigEndian(800_s16)
    writer.writeBigEndian(-800_s16)
    writer.writeBigEndian(-70000_s32)
    writer.writeBigEndian(-5_000_000_000_s64)
    writer.writeBigEndian(200_u8)
    writer.writeBigEndian(-100_s8)

    // 800 is 0x0320, so a big-endian field stores its high byte first.
    Swag.require(Slice.equals(buffer[0 until 2], [0x03, 0x20]))
    Swag.require(Slice.equals(buffer[2 until 4], [0xFC, 0xE0]))

    var reader = ByteStream.openRead(buffer.toSlice())
    Swag.require(expect reader.readBigEndian!{s16}() == 800)
    Swag.require(expect reader.readBigEndian!{s16}() == -800)
    Swag.require(expect reader.readBigEndian!{s32}() == -70000)
    Swag.require(expect reader.readBigEndian!{s64}() == -5_000_000_000)
    Swag.require(expect reader.readBigEndian!{u8}() == 200)
    Swag.require(expect reader.readBigEndian!{s8}() == -100)
    Swag.require(reader.position() == 18)
}

#test
{
    var buffer: Array!{u8}
    var writer = ByteStream.openWrite(ref buffer)
    writer.writeLittleEndian(800_s16)
    writer.writeLittleEndian(-70000_s32)
    writer.writeLittleEndian(-100_s8)

    Swag.require(Slice.equals(buffer[0 until 2], [0x20, 0x03]))

    var reader = ByteStream.openRead(buffer.toSlice())
    Swag.require(expect reader.readLittleEndian!{s16}() == 800)
    Swag.require(expect reader.readLittleEndian!{s32}() == -70000)
    Swag.require(expect reader.readLittleEndian!{s8}() == -100)
    Swag.require(reader.position() == 7)
}

#test
{
    var buffer: Array!{u8}
    var writer = ByteStream.openWrite(ref buffer)
    writer.writeSizedString("sample with 16 B")
    writer.writeSizedString("")

    // A 32-bit little-endian byte count precedes the bytes.
    Swag.require(buffer.count == 4 + 16 + 4)
    Swag.require(Slice.equals(buffer[0 until 4], [16, 0, 0, 0]))

    var reader  = ByteStream.openRead(buffer.toSlice())
    let decoded = expect reader.readSizedString()
    Swag.require(decoded == "sample with 16 B")
    Swag.require(decoded.capacity > decoded.count and decoded.buffer![decoded.count] == 0)
    Swag.require((expect reader.readSizedString()).isEmpty())
    Swag.require(reader.isEof() or reader.position() == buffer.count)
}

// Read the unaligned prefix and binary payload through a repositioned write stream.
#test
{
    let input: [StringSmallSize + 1] u8 = [0x41, 0, 0xFF, 0x80, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]
    for count in StringSmallSize - 1 to StringSmallSize + 1
    {
        var buffer: Array!{u8}
        var stream = ByteStream.openWrite(ref buffer)
        stream.writeNative!{u8}(0xA5)
        stream.writeSizedString(Swag.makeString(input.buffer, count))
        Swag.require(Slice.equals(buffer[1 until 5], [cast(u8, count), 0, 0, 0]))

        stream.setPosition(1)
        let decoded = expect stream.readSizedString(count)
        Swag.require(Slice.equals(cast([..] const u8, decoded), input[0 until count]))
        Swag.require(decoded.capacity > decoded.count and decoded.buffer![decoded.count] == 0)
        Swag.require(stream.position() == buffer.count and not stream.isEof())
    }
}

#test
{
    let source    = [0_u8]
    let oversized = Swag.makeString(source.buffer, cast(u64, Swag.U32.Max) + 1)
    var buffer: Array!{u8}
    var writer    = ByteStream.openWrite(ref buffer)

    let rejected = Swag.catchPanic(func|ref writer, oversized|() { writer.writeSizedString(oversized) })
    Swag.require(rejected.raised and rejected.message() == "sized string exceeds the 32-bit byte-count limit")
    Swag.require(buffer.isEmpty())
}

// A partial length prefix fails without consuming any of it.
#test
{
    let input: [4] u8 = [0xA5, 6, 0, 0]
    for available in #sizeof(u32)
    {
        var reader = ByteStream.openRead(input[0 until 1 + available])
        reader.setPosition(1)

        var outcome: Swag.Error
        discard catch reader.readSizedString() into outcome
        let error = outcome.value()
        Swag.require(error is Errors.OverflowError)
        Swag.require(Errors.message(error) == "byte stream overflow")
        Swag.require(reader.position() == 1)
    }
}

// A stored count beyond the cap must fail instead of reserving it.
#test
{
    var buffer: Array!{u8}
    var writer = ByteStream.openWrite(ref buffer)
    writer.writeSizedString("too long")

    var reader = ByteStream.openRead(buffer.toSlice())
    var errOutcome: Swag.Error
    discard catch reader.readSizedString(4) into errOutcome
    let error = errOutcome.value()
    Swag.require(error is Errors.OverflowError)
    Swag.require(Errors.message(error) == "sized string is too long")
    Swag.require(reader.position() == #sizeof(u32) and reader.peekU8() == 't')
}

// A truncated payload must fail rather than read past the end.
#test
{
    var buffer: Array!{u8}
    var writer = ByteStream.openWrite(ref buffer)
    writer.writeSizedString("sample")
    buffer.resize(buffer.count - 2)

    var reader = ByteStream.openRead(buffer.toSlice())
    var errOutcome: Swag.Error
    discard catch reader.readSizedString() into errOutcome
    let error = errOutcome.value()
    Swag.require(error is Errors.OverflowError)
    Swag.require(Errors.message(error) == "sized string is longer than the remaining input")
    Swag.require(reader.position() == #sizeof(u32) and reader.peekU8() == 's')
}

// A zero-byte read from an empty stream does not ask for backing storage.
#test
{
    var bytes: Array!{u8}
    var stream    = ByteStream.openWrite(ref bytes)
    var byte:  u8 = 0xA5
    expect stream.readBytes(ref byte, 0)
    Swag.require(byte == 0xA5 and stream.position() == 0)
}

// Oversized reads fail before touching the destination or advancing the cursor.
#test
{
    let input  = [0x10_u8, 0x20, 0x30, 0x40]
    var stream = ByteStream.openRead(input)
    stream.setPosition(1)

    var byte: u8 = 0xA5
    var oversizedReadOutcome: Swag.Error
    discard catch stream.readBytes(ref byte, Swag.U64.Max) into oversizedReadOutcome
    let error = oversizedReadOutcome.value()
    Swag.require(error is Errors.OverflowError)
    Swag.require(byte == 0xA5 and stream.position() == 1)

    let next = expect stream.readNative!{u8}()
    Swag.require(next == 0x20 and stream.position() == 2)

    var nativeReadOutcome: Swag.Error
    discard catch stream.readNative!{u32}() into nativeReadOutcome
    let nativeError = nativeReadOutcome.value()
    Swag.require(nativeError is Errors.OverflowError)
    Swag.require(stream.position() == 2)

    var tail: [2] u8
    expect stream.readBytes(ref tail[0], tail.count)
    Swag.require(Slice.equals(tail, [0x30, 0x40]))
    Swag.require(stream.position() == input.count)

    expect stream.readBytes(ref byte, 0)
    var endReadOutcome: Swag.Error
    discard catch stream.readBytes(ref byte, 1) into endReadOutcome
    let endError = endReadOutcome.value()
    Swag.require(endError is Errors.OverflowError)
    Swag.require(byte == 0xA5 and stream.position() == input.count)
}

// readBytes supports overlapping source and destination ranges like memmove.
#test
{
    var input: [6] u8 = [0x10, 0x20, 0x30, 0x40, 0x50, 0x60]
    var reader        = ByteStream.openRead(input)
    expect reader.readBytes(ref input[1], 4)
    Swag.require(Slice.equals(input, [0x10, 0x10, 0x20, 0x30, 0x40, 0x60]))
    Swag.require(reader.position() == 4 and not reader.isEof())
}

// Writes at an earlier position replace bytes without truncating the tail; appending
// afterwards continues from the cursor and keeps the longest resulting length.
#test
{
    var bytes: Array!{u8}
    bytes.add([1_u8, 2, 3, 4, 5])
    var writer = ByteStream.openWrite(ref bytes)
    writer.setPosition(2)
    writer.writeLittleEndian(0xBBAA_u16)
    Swag.require(Slice.equals(bytes.toSlice(), [1, 2, 0xAA, 0xBB, 5]))
    Swag.require(writer.position() == 4 and writer.length() == 5)

    writer.writeBytes([0xCC, 0xDD])
    Swag.require(Slice.equals(bytes.toSlice(), [1, 2, 0xAA, 0xBB, 0xCC, 0xDD]))
    Swag.require(writer.position() == 6 and writer.length() == 6)
}
