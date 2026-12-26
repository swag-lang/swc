#global private

using Swag, Core.Errors

// Exact reads distinguish a complete value from a short read at the end of the file.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_filestream_exact.tmp")
    defer discard catch File.delete(fileName)

    var stream = expect File.open(fileName, .CreateNew, .ReadWrite, .Read)
    defer stream.close()

    var expected: u32 = 0x1234_5678
    let bytes         = Swag.makeSlice(cast([*] const u8, ref expected), #sizeof(u32))
    expect stream.writeAll(bytes)
    expect stream.flush()
    Swag.require(expect stream.position() == #sizeof(u32))
    expect stream.seek(.Current, cast #bit (u64, -2_s64))
    Swag.require(expect stream.position() == 2)

    expect stream.seek(.Begin, 0)
    var value: u32
    Swag.require(expect stream.readValue(ref value))
    Swag.require(value == expected)

    expect stream.seek(.Begin, 0)
    var recovered: [4] u8
    Swag.require(expect stream.readExact(recovered))
    Swag.require(Slice.equals(recovered, bytes))

    expect stream.seek(.Begin, 2)
    var partial: [3] u8
    Swag.require(not (expect stream.readExact(partial)))
    Swag.require(expect stream.position() == #sizeof(u32))
}

// Offset reads and writes leave the cursor immediately after the transferred bytes.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_filestream_at.tmp")
    defer discard catch File.delete(fileName)

    var stream = expect File.open(fileName, .CreateNew, .ReadWrite, .Read)
    defer stream.close()

    let initial: [4] u8 = [0x10, 0x20, 0x30, 0x40]
    expect stream.writeAll(initial)
    expect stream.writeAllAt(1, [0xAA_u8, 0xBB])
    Swag.require(expect stream.position() == 3)

    var pair: [2] u8
    Swag.require(expect stream.readExactAt(1, pair))
    Swag.require(Slice.equals(pair, [0xAA_u8, 0xBB]))
    Swag.require(expect stream.position() == 3)

    var tail: [3] u8
    Swag.require(not (expect stream.readExactAt(2, tail)))
    Swag.require(tail[0] == 0xBB and tail[1] == 0x40)
    Swag.require(expect stream.position() == 4)
}

// Invalid seek origins fail without moving the cursor or changing file contents.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_filestream_invalid_origin.tmp")
    defer discard catch File.delete(fileName)

    var stream = expect File.open(fileName, .CreateNew, .ReadWrite, .Read)
    defer stream.close()
    let original: [4] u8 = [0x10, 0x20, 0x30, 0x40]
    expect stream.writeAll(original)
    expect stream.seek(.Begin, 2)

    // Swag rejects numeric casts to enums, so build an invalid value through its raw bytes.
    var invalidOrigin: File.SeekOrigin
    var invalidBytes:  [#sizeof(File.SeekOrigin)] u8
    for index in invalidBytes.count
    {
        invalidBytes[index] = 0xFF
    }

    Memory.copy(ref invalidOrigin, invalidBytes.buffer, invalidBytes.count)

    requireError(try stream.seek(invalidOrigin, 0), Errors.BadParameterError)
    Swag.require(expect stream.position() == 2)
    Swag.require(expect stream.size() == original.count)

    expect stream.seek(.Begin, 0)
    var recovered: [4] u8
    Swag.require(expect stream.readExact(recovered))
    Swag.require(Slice.equals(recovered, original))
}

// A value is read from any bytes, so its type holds only numbers: 2 is no `bool` and no case of an enum, and chosen bytes would break
// what a private field promises.
#test
{
    enum Kind: u8 { First, Second }
    struct Numbers { a: u32, b: [2] f32 }
    struct Flagged { a: u32, flag: bool }
    struct Counted { private count: u32 }

    #assert(Slice.isRecordValue(Numbers))
    #assert(not Slice.isRecordValue(bool))
    #assert(not Slice.isRecordValue(rune))
    #assert(not Slice.isRecordValue(Kind))
    #assert(not Slice.isRecordValue(Flagged))
    #assert(not Slice.isRecordValue(Counted))
}
