#global if #command == Swag.CompilerCommand.Test
#global private

using Compress

// The second block copies sixteen bytes from the first. Both block checksums and
// the content checksum are present, with no advertised content size.
const LinkedFrame: [?] u8 = [
    0x04, 0x22, 0x4D, 0x18, 0x54, 0x40, 0xAE, 0x10, 0x00, 0x00, 0x80, 0x61, 0x62, 0x63,
    0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6A, 0x6B, 0x6C, 0x6D, 0x6E, 0x6F, 0x70, 0x62,
    0x8B, 0x2D, 0x9D, 0x09, 0x00, 0x00, 0x00, 0x0C, 0x10, 0x00, 0x50, 0x74, 0x61, 0x69,
    0x6C, 0x21, 0xD0, 0x13, 0x07, 0xE6, 0x00, 0x00, 0x00, 0x00, 0x8A, 0x33, 0x1C, 0x7B]

const LinkedText        = "abcdefghijklmnopabcdefghijklmnoptail!"
const Skippable: [?] u8 = [0x5A, 0x2A, 0x4D, 0x18, 3, 0, 0, 0, 11, 22, 33]

#test
{
    let plain = expect Lz4Frame.decompress(LinkedFrame, maxOutputSize: LinkedText.count)
    Swag.require(Slice.equals(plain.toSlice(), LinkedText))

    for size in LinkedFrame.count
    {
        var error: Swag.Error
        discard catch Lz4Frame.decompress(LinkedFrame[until size], LinkedText.count) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }
}

#test
{
    var frame: Array!{u8}
    frame.add(LinkedFrame)
    for index in [6_u64, 27, 44, LinkedFrame.count - 1]
    {
        frame[index] ^= 0x80
        var error: Swag.Error
        discard catch Lz4Frame.decompress(frame.toSlice(), LinkedText.count) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
        frame[index] ^= 0x80
    }

    // Only the descriptor changes. An independent block cannot see the first block.
    frame[4] = 0x74
    frame[6] = 0xBD
    var historyError: Swag.Error
    discard catch Lz4Frame.decompress(frame.toSlice(), LinkedText.count) into historyError
    Swag.require(historyError.value() is Errors.InvalidFormatError)
}

#test
{
    let empty = expect Lz4Frame.compress("")
    let last  = expect Lz4Frame.compress("more")
    var frames: Array!{u8}
    frames.add(Skippable)
    frames.add(LinkedFrame)
    frames.add(empty.toSlice())
    frames.add(last.toSlice())

    const Expected = "abcdefghijklmnopabcdefghijklmnoptail!more"
    var output: [Expected.count + 2] u8
    output[0] = 13
    output[output.count - 1] = 31
    let destination = output[1 until output.count - 1]
    let written     = expect Lz4Frame.decompressInto(destination, frames.toSlice())
    Swag.require(written == Expected.count and Slice.equals(destination, Expected))
    Swag.require(output[0] == 13 and output[output.count - 1] == 31)

    let decodedEmpty = expect Lz4Frame.decompress(empty.toSlice(), 0)
    Swag.require(not decodedEmpty.count)
    let skipped = expect Lz4Frame.decompress(Skippable, 0)
    Swag.require(not skipped.count)

    var limitError: Swag.Error
    discard catch Lz4Frame.decompress(LinkedFrame, LinkedText.count - 1) into limitError
    Swag.require(limitError.value() is Errors.UnsupportedFormatError)

    var overlapError: Swag.Error
    discard catch Lz4Frame.decompressInto(frames.toSlice(), frames.toSlice()) into overlapError
    Swag.require(overlapError.value() is Errors.BadParameterError)
}

#test
{
    const BlockSize = 256_u64 * 1024
    var data: Array!{u8}
    data.resize(BlockSize + 10013)
    var random = 17_u32
    for index in BlockSize
    {
        random      ^= random << 13
        random      ^= random >> 17
        random      ^= random << 5
        data[index] = Math.byteAt(random, 0)
    }

    for index in BlockSize until data.count
    {
        data[index] = cast(u8, index % 9)
    }

    let packed = expect Lz4Frame.compress(data.toSlice())
    Swag.require((packed[15 + 3] & 0x80) != 0)
    Swag.require((packed[15 + 4 + BlockSize + 3] & 0x80) == 0)
    let decoded = expect Lz4Frame.decompress(packed.toSlice(), maxOutputSize: data.count)
    Swag.require(Slice.equals(decoded.toSlice(), data.toSlice()))
}

#test
{
    const BlockSize = 256_u64 * 1024
    var data: Array!{u8}
    data.resize(8 * BlockSize + 19)
    var random = 17_u32
    for block in 9
    {
        let start = BlockSize * block
        let count = Math.min(BlockSize, data.count - start)
        if block & 1
        {
            for index in start until start + count
            {
                random      ^= random << 13
                random      ^= random >> 17
                random      ^= random << 5
                data[index] = Math.byteAt(random, 0)
            }
        }
        else
        {
            Memory.set(data.storage() + start, cast(u8, block), count)
        }
    }

    let packed  = expect Lz4Frame.compress(data.toSlice())
    let compact = expect Lz4Frame.compressCompact(data.toSlice())
    var scratch: Swag.ScratchAllocator
    scratch.setCapacity(1024 * 1024, unwrap Swag.getContext().allocator)
    defer scratch.release()
    let allocator: Swag.IAllocator = ref scratch
    Memory.withAllocator(allocator)
    {
        let serial = expect Lz4Frame.compress(data.toSlice())
        Swag.require(Slice.equals(serial.toSlice(), packed.toSlice()))
        let compactSerial = expect Lz4Frame.compressCompact(data.toSlice())
        Swag.require(Slice.equals(compactSerial.toSlice(), compact.toSlice()))
    }

    let decoded = expect Lz4Frame.decompress(packed.toSlice(), maxOutputSize: data.count)
    Swag.require(Slice.equals(decoded.toSlice(), data.toSlice()))
    let decodedCompact = expect Lz4Frame.decompress(compact.toSlice(), data.count)
    Swag.require(Slice.equals(decodedCompact.toSlice(), data.toSlice()))
}

#test
{
    const BlockSize = 256_u64 * 1024
    const Sizes     = [BlockSize - 37, BlockSize, BlockSize - 3, BlockSize, BlockSize,
                       BlockSize, BlockSize, BlockSize, BlockSize, BlockSize]
    var data: Array!{u8}
    data.resize(10 * BlockSize - 40)

    var random = 17_u32
    for index in Sizes[0]
    {
        random      ^= random << 13
        random      ^= random >> 17
        random      ^= random << 5
        data[index] = Math.byteAt(random, 0)
    }

    var start = Sizes[0]
    for index in 1 until Sizes.count
    {
        Memory.set(data.storage() + start, cast(u8, index), Sizes[index])
        start += Sizes[index]
    }

    // Reframe the same content with short blocks before the end of the frame.
    const HeaderSize  = 15
    const TrailerSize = 8
    let full = expect Lz4Frame.compress(data.toSlice())
    var frame: Array!{u8}
    frame.add(full.toSlice()[until HeaderSize])
    start = 0
    for size in Sizes
    {
        let block = expect Lz4Frame.compress(data.toSlice()[start until start + size])
        frame.add(block.toSlice()[HeaderSize until block.count - TrailerSize])
        start += size
    }

    frame.add(full.toSlice()[full.count - TrailerSize to])

    var buffer: Array!{u8}
    buffer.resize(data.count + 2)
    buffer[0] = 13
    buffer[buffer.count - 1] = 31
    let output  = buffer.toSlice()[1 until buffer.count - 1]
    let written = expect Lz4Frame.decompressInto(output, frame.toSlice())
    Swag.require(written == data.count and Slice.equals(output, data.toSlice()))
    Swag.require(buffer[0] == 13 and buffer[buffer.count - 1] == 31)

    let decoded = expect Lz4Frame.decompress(frame.toSlice(), data.count)
    Swag.require(Slice.equals(decoded.toSlice(), data.toSlice()))

    var limitError: Swag.Error
    discard catch Lz4Frame.decompress(frame.toSlice(), data.count - 1) into limitError
    Swag.require(limitError.value() is Errors.UnsupportedFormatError)

    // Clear the decoded-size flag, omit its eight bytes, and replace the header checksum.
    var withoutSize: Array!{u8}
    withoutSize.add([0x04_u8, 0x22, 0x4D, 0x18, 0x64, 0x50, 0x08])
    withoutSize.add(frame.toSlice()[HeaderSize to])
    let decodedWithoutSize = expect Lz4Frame.decompress(withoutSize.toSlice(), data.count)
    Swag.require(Slice.equals(decodedWithoutSize.toSlice(), data.toSlice()))
    discard catch Lz4Frame.decompress(withoutSize.toSlice(), data.count - 1) into limitError
    Swag.require(limitError.value() is Errors.UnsupportedFormatError)

    buffer.resize(data.count + 4096)
    Memory.set(buffer.storage() + data.count, 0xA7, buffer.count - data.count)
    let writtenWithoutSize = expect Lz4Frame.decompressInto(buffer.toSlice(), withoutSize.toSlice())
    Swag.require(writtenWithoutSize == data.count)
    Swag.require(Slice.equals(buffer.toSlice()[until writtenWithoutSize], data.toSlice()))
    for value in buffer.toSlice()[writtenWithoutSize to]
    {
        Swag.require(value == 0xA7)
    }

    frame[frame.count - 1] ^= 0x80
    var checksumError: Swag.Error
    discard catch Lz4Frame.decompressInto(buffer.toSlice(), frame.toSlice()) into checksumError
    Swag.require(checksumError.value() is Errors.InvalidFormatError)
}

// A short final match can use the wide stores if the caller's output has spare space.
#test
{
    const Frame: [?] u8 = [
        0x04, 0x22, 0x4D, 0x18, 0x60, 0x40, 0x82, 17, 0, 0, 0,
        0x83, 'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 8, 0,
        0x50, 't', 'a', 'i', 'l', '!', 0, 0, 0, 0]
    const Expected = "abcdefghabcdefgtail!"
    var output: [64] u8
    Memory.set(ref output[0], 0xA7, output.count)
    let written = expect Lz4Frame.decompressInto(output, Frame)
    Swag.require(written == Expected.count and Slice.equals(output[until written], Expected))
    for value in output[written to]
    {
        Swag.require(value == 0xA7)
    }
}

// Independent stored blocks carry a checksum even without a decoded-size field.
#test
{
    const BlockBytes     = 64_u64 * 1024
    const Blocks         = 8_u64
    const Header: [?] u8 = [0x04, 0x22, 0x4D, 0x18, 0x70, 0x40, 0xAD]
    const Stored: [?] u8 = [0, 0, 1, 0x80]
    const Digest: [?] u8 = [0x05, 0xEA, 0xEA, 0x08]
    var data: Array!{u8}
    data.resize(Blocks * BlockBytes)
    Memory.set(data.storage(), 0xA7, data.count)

    var frame: Array!{u8}
    frame.add(Header)
    for Blocks
    {
        frame.add(Stored)
        frame.add(data.toSlice()[until BlockBytes])
        frame.add(Digest)
    }

    frame.add([0_u8, 0, 0, 0])

    var output: Array!{u8}
    output.resize(data.count + 19)
    Memory.set(output.storage() + data.count, 0xD5, output.count - data.count)
    let written = expect Lz4Frame.decompressInto(output.toSlice(), frame.toSlice())
    Swag.require(written == data.count and Slice.equals(output.toSlice()[until written], data.toSlice()))
    for byte in output.toSlice()[written to]
    {
        Swag.require(byte == 0xD5)
    }

    let offset = Header.count + 5 * (Stored.count + BlockBytes + Digest.count) + Stored.count + BlockBytes
    var error: Swag.Error
    discard catch Lz4Frame.decompressInto(output.toSlice(), frame.toSlice()[until offset + 3]) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
    frame[offset] ^= 0x80
    discard catch Lz4Frame.decompressInto(output.toSlice(), frame.toSlice()) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}
