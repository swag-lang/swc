#global #[Swag.StrictSafety]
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
    let bytes         = Slice.asBytes([expected])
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

    #[Swag.Trusted("Copies as many bytes as the origin has, to make a value that no case of its enum has")]
    {
        Memory.copy(ref invalidOrigin, invalidBytes.buffer, invalidBytes.count)
    }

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

// An appending read keeps what the output had, and only the bytes that were read after it.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_filestream_append.tmp")
    defer discard catch File.delete(fileName)
    expect File.writeAllText(fileName, "abcdefgh")

    var stream = expect File.openRead(fileName)
    var bytes: Array!{u8}
    bytes.add('>')
    Swag.require((expect stream.appendTo(ref bytes, 3)) == 3)
    Swag.require(Slice.equals(bytes.toSlice(), cast([..] const u8, ">abc")))
    Swag.require((expect stream.appendTo(ref bytes, 0)) == 0)
    Swag.require(expect stream.appendExactTo(ref bytes, 2))
    Swag.require(Slice.equals(bytes.toSlice(), cast([..] const u8, ">abcde")))

    // Four bytes are asked, and three are left: none of them stays.
    Swag.require(not (expect stream.appendExactTo(ref bytes, 4)))
    Swag.require(Slice.equals(bytes.toSlice(), cast([..] const u8, ">abcde")))

    expect stream.seek(.Begin, 5)
    Swag.require((expect stream.appendTo(ref bytes, 100)) == 3)
    Swag.require(Slice.equals(bytes.toSlice(), cast([..] const u8, ">abcdefgh")))
    Swag.require((expect stream.appendTo(ref bytes, 100)) == 0 and bytes.count == 9)

    expect stream.seek(.Begin, 0)
    var text = String.from("> ")
    Swag.require((expect stream.appendTo(ref text, 100)) == 8)
    #[Swag.Trusted("A string keeps a zero after its bytes")]
    {
        Swag.require(text == "> abcdefgh" and text.storage()[text.count] == 0)
    }
}

// A read that fails leaves the output as it was.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_filestream_append_failure.tmp")
    expect File.writeAllText(fileName, "abcdefgh")
    var stream = expect File.openReadLive(fileName)
    var bytes: Array!{u8}
    Swag.require((expect stream.appendTo(ref bytes, 2)) == 2)
    var text = String.from("kept")
    expect File.delete(fileName)

    let count = catch stream.appendTo(ref bytes, 4)
    {
        Swag.require(Slice.equals(bytes.toSlice(), cast([..] const u8, "ab")))
        let length = catch stream.appendTo(ref text, 4)
        {
            #[Swag.Trusted("A string keeps a zero after its bytes")]
            {
                Swag.require(text == "kept" and text.storage()[4] == 0)
            }

            return
        }

        Swag.require(length == Swag.U64.Max, "the read of a deleted file fails")
        return
    }

    Swag.require(count == Swag.U64.Max, "the read of a deleted file fails")
}
