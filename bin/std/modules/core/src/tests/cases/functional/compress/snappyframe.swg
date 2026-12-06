#global if #command == Swag.CompilerCommand.Test
#global private

using Compress

const Identifier: [?] u8 = [0xFF, 6, 0, 0, 's', 'N', 'a', 'P', 'p', 'Y']

#test
{
    const Text = "123456789"

    // The CRC-32C value 0xE3069283 becomes 0xC78AB0E5 after masking.
    const PlainChunk: [?] u8 = [1, 13, 0, 0, 0xE5, 0xB0, 0x8A, 0xC7, '1', '2', '3', '4', '5', '6', '7', '8', '9']
    var frame: Array!{u8}
    frame.add(Identifier)
    frame.add(PlainChunk)
    let encoded = expect SnappyFrame.compress(Text)
    Swag.require(Slice.equals(encoded.toSlice(), frame.toSlice()))
    let decoded = expect SnappyFrame.decompress(frame.toSlice(), Text.count)
    Swag.require(Slice.equals(decoded.toSlice(), Text))

    let empty = expect SnappyFrame.compress("")
    Swag.require(Slice.equals(empty.toSlice(), Identifier))
    let plain = expect SnappyFrame.decompress(Identifier, 0)
    Swag.require(not plain.count)

    // Empty data chunks carry the masked checksum of zero bytes.
    const EmptyStored: [?] u8 = [1, 4, 0, 0, 0xD8, 0xEA, 0x82, 0xA2]
    const EmptyPacked: [?] u8 = [0, 5, 0, 0, 0xD8, 0xEA, 0x82, 0xA2, 0]
    var emptyChunks: Array!{u8}
    emptyChunks.add(Identifier)
    emptyChunks.add(EmptyStored)
    emptyChunks.add(EmptyPacked)
    let emptyDecoded = expect SnappyFrame.decompress(emptyChunks.toSlice(), 0)
    Swag.require(not emptyDecoded.count)

    for size in frame.count where size != Identifier.count
    {
        var truncated: Swag.Error
        discard catch SnappyFrame.decompress(frame.toSlice()[until size], Text.count) into truncated
        Swag.require(truncated.value() is Errors.InvalidFormatError)
    }

    frame[Identifier.count + 4] ^= 1
    var checksum: Swag.Error
    discard catch SnappyFrame.decompress(frame.toSlice(), Text.count) into checksum
    Swag.require(checksum.value() is Errors.InvalidFormatError)

    var overlap: Swag.Error
    discard catch SnappyFrame.decompressInto(frame.toSlice(), frame.toSlice()) into overlap
    Swag.require(overlap.value() is Errors.BadParameterError)
}

#[Swag.TestTag("stress")]
#test
{
    const BlockBytes = 64_u64 * 1024
    var input  = Array!{u8}.createBuffer(20 * BlockBytes + 173)
    var random = 17_u32
    for byte in input.count
    {
        random      ^= random << 13
        random      ^= random >> 17
        random      ^= random << 5
        input[byte] = byte & BlockBytes ? "snappy-frame"[byte % 12] : Math.byteAt(random, 0)
    }

    let encoded = expect SnappyFrame.compress(input.toSlice())
    Swag.require(encoded[Identifier.count] == 1)
    Swag.require(encoded[Identifier.count + BlockBytes + 8] == 0)
    let second = expect SnappyFrame.compress("tail")
    var stream: Array!{u8}
    stream.add(encoded.toSlice())
    const Skippable: [?] u8 = [0xFE, 3, 0, 0, 19, 23, 31]
    stream.add(Skippable)
    stream.add(second.toSlice())
    input.add("tail")

    let owned = expect SnappyFrame.decompress(stream.toSlice(), input.count)
    Swag.require(Slice.equals(owned.toSlice(), input.toSlice()))

    var scratch: Swag.ScratchAllocator
    scratch.setCapacity(4096, unwrap Swag.getContext().allocator)
    defer scratch.release()
    let allocator: Swag.IAllocator = ref scratch
    Memory.withAllocator(allocator)
    {
        let single = expect SnappyFrame.compress(input.toSlice()[until input.count - 4])
        Swag.require(Slice.equals(single.toSlice(), encoded.toSlice()))
        let serial = expect SnappyFrame.decompress(stream.toSlice(), input.count)
        Swag.require(Slice.equals(serial.toSlice(), input.toSlice()))
    }

    var output = Array!{u8}.createBuffer(input.count + 2)
    output[output.count - 1] = 0xA7
    output[0] = 0x37
    let size = expect SnappyFrame.decompressInto(output.toSlice()[1 to], stream.toSlice())
    Swag.require(size == input.count)
    Swag.require(Slice.equals(output.toSlice()[1 until size + 1], input.toSlice()))
    Swag.require(output[0] == 0x37 and output[output.count - 1] == 0xA7)

    var limited: Swag.Error
    discard catch SnappyFrame.decompressInto(output.toSlice()[until input.count - 1], stream.toSlice()) into limited
    Swag.require(limited.value() is Errors.UnsupportedFormatError)

    stream[Identifier.count + 4] ^= 1
    var corrupt: Swag.Error
    discard catch SnappyFrame.decompress(stream.toSlice(), input.count) into corrupt
    Swag.require(corrupt.value() is Errors.InvalidFormatError)
}

#test
{
    var frame: Array!{u8}
    frame.add(Identifier)
    const Reserved: [?] u8 = [2, 0, 0, 0]
    frame.add(Reserved)
    var unsupported: Swag.Error
    discard catch SnappyFrame.decompress(frame.toSlice(), 0) into unsupported
    Swag.require(unsupported.value() is Errors.UnsupportedFormatError)

    frame.resize(Identifier.count)
    var large = Array!{u8}.createBuffer(64 * 1024 + 1)
    Memory.set(large.storage(), 7, large.count)
    let packed = expect Snappy.compress(large.toSlice())
    let prefix = cast([*] u32, frame.emplaceAddress(8))
    prefix[0] = Math.nativeToLittleEndian(cast(u32, (packed.count + 4) << 8))
    prefix[1] = 0
    frame.add(packed.toSlice())
    var malformed: Swag.Error
    discard catch SnappyFrame.decompress(frame.toSlice(), large.count) into malformed
    Swag.require(malformed.value() is Errors.InvalidFormatError)
}

#test
{
    // Lengths around word, vector, and carry-less folding boundaries.
    const Lengths = [1, 7, 8, 15, 16, 17, 31, 32, 63, 64, 65, 66, 79, 80, 81,
                     127, 128, 159, 160, 161, 255, 256, 767, 768, 769, 1023, 1024, 1025, 2047, 2048,
                     2049, 65535, 65536]
    const Markers = [
        0x49258FD2_u32, 0x3D09A506, 0x55C3118E, 0xCEE63AB3, 0x0D7AE630,
        0xF76EFFF7, 0x929B910C, 0x7E2A6FF2, 0xE53860AE, 0x0BE83DE5,
        0xC7D47F89, 0x14BA346E, 0x94CD3C0E, 0xC674CD0F, 0xF92E8FBB,
        0x2891707A, 0x5DCA047A, 0xA7CE64DE, 0x401FBCDC, 0xCF288008,
        0x1C41FEB3, 0xEAE17A48, 0xD87B7F9A, 0x8952590F, 0xFB15F6D8,
        0xDE618849, 0xBCB69687, 0xE8925C3D, 0x67DB599F, 0xA92EF5BF,
        0xDE5536D0, 0xFE6485C5, 0xA8B71EB7]
    var input: [65536] u8
    for index in input.count
    {
        input[index] = cast(u8, (index * 37 + (index >> 3)) & 255)
    }

    for size, index in Lengths
    {
        let wire = expect SnappyFrame.compress(input[until size])
        let crc  = Math.littleEndianToNative(cast([*] const u32, wire.storage() + Identifier.count + 4)[0])
        Swag.require(crc == Markers[index])
    }
}

#[Swag.TestTag("stress")]
#test
{
    const Size = 17_u64 * 1024 * 1024 + 211
    var input  = Array!{u8}.createBuffer(Size)
    var random = 17_u32
    for index in input.count
    {
        random       ^= random << 13
        random       ^= random >> 17
        random       ^= random << 5
        input[index] = Math.byteAt(random, 0)
    }

    let packed = expect SnappyFrame.compress(input.toSlice())
    Swag.require(packed.count > 16 * 1024 * 1024)
    let output = expect SnappyFrame.decompress(packed.toSlice(), input.count)
    Swag.require(Slice.equals(output.toSlice(), input.toSlice()))

    var limited: Swag.Error
    discard catch SnappyFrame.decompress(packed.toSlice(), input.count - 1) into limited
    Swag.require(limited.value() is Errors.UnsupportedFormatError)
}
