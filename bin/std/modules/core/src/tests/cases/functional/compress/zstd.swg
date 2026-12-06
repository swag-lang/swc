#global if #command == Swag.CompilerCommand.Test
#global private

using Compress

// A checked frame with a Huffman literal table whose weights are themselves FSE-coded.
const HuffmanFrame: [?] u8 = [
    0x28, 0xB5, 0x2F, 0xFD, 0x24, 0x80, 0x9D, 0x02, 0x00, 0x02, 0xC8, 0x13, 0x0F, 0xB0,
    0x25, 0x0F, 0x8C, 0x5C, 0x23, 0x45, 0x32, 0xC9, 0x7A, 0x92, 0x24, 0x49, 0x45, 0x05,
    0x33, 0x99, 0xDE, 0xD8, 0x43, 0x34, 0x20, 0x2B, 0xAF, 0xF3, 0xD8, 0x6F, 0x98, 0xC2,
    0x09, 0x21, 0xDB, 0xB9, 0x9B, 0x54, 0xBB, 0x5B, 0x09, 0x33, 0xFE, 0x2B, 0xB6, 0x95,
    0x80, 0x94, 0xD3, 0x92, 0x81, 0x82, 0x5F, 0x44, 0x6C, 0x41, 0xDA, 0x93, 0x58, 0x19,
    0xF4, 0xC2, 0x82, 0xAE, 0x68, 0x64, 0xFE, 0x5A, 0xF5, 0x83, 0x71, 0x31, 0x82, 0xAC,
    0x36, 0x54, 0x2E, 0x5A, 0xBC, 0xB3, 0x3F, 0x00, 0xDD, 0xF5, 0xAD, 0x00]

// The header omits the decoded size. The block has a long match and a checksum.
const UnknownSizeFrame: [?] u8 = [
    0x28, 0xB5, 0x2F, 0xFD, 0x04, 0x58, 0x95, 0x00, 0x00, 0x50, 0x73, 0x77, 0x61, 0x67, 0x2D, 0x7A,
    0x73, 0x74, 0x64, 0x2D, 0x01, 0x00, 0x63, 0x11, 0xCD, 0x0B, 0x12, 0x20, 0xF4, 0x28, 0x80]
const UnknownSize       = 70000_u64
const Skippable: [?] u8 = [0x5A, 0x2A, 0x4D, 0x18, 3, 0, 0, 0, 11, 22, 33]

func fillLetters(output: [..] u8)
{
    var random = 13_u32
    for index in output.count
    {
        random        ^= random << 13
        random        ^= random >> 17
        random        ^= random << 5
        output[index] = cast(u8, 'a' + (random & 15))
    }
}

#test
{
    var expected: [128] u8
    fillLetters(expected)
    let plain = expect Zstd.decompress(HuffmanFrame, expected.count)
    Swag.require(Slice.equals(plain.toSlice(), expected))

    for size in HuffmanFrame.count
    {
        var error: Swag.Error
        discard catch Zstd.decompress(HuffmanFrame[until size], expected.count) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }

    var corrupt: Array!{u8}
    corrupt.add(HuffmanFrame)
    corrupt[corrupt.count - 1] ^= 0x80
    var error: Swag.Error
    discard catch Zstd.decompress(corrupt.toSlice(), expected.count) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

#test
{
    const Period = "swag-zstd-"
    const Suffix = "last frame"
    let last  = Zstd.compress(Suffix)
    let empty = Zstd.compress("")
    var frames: Array!{u8}
    frames.add(UnknownSizeFrame)
    frames.add(Skippable)
    frames.add(empty.toSlice())
    frames.add(last.toSlice())

    const Size = UnknownSize + Suffix.count
    var output: [Size + 2] u8
    output[0]        = 37
    output[Size + 1] = 73
    let destination = output[1 until Size + 1]
    let written     = expect Zstd.decompressInto(destination, frames.toSlice())
    Swag.require(written == Size and output[0] == 37 and output[Size + 1] == 73)
    for index in UnknownSize
    {
        Swag.require(destination[index] == Period[index % Period.count])
    }

    Swag.require(Slice.equals(destination[UnknownSize to], Suffix))

    var limitError: Swag.Error
    discard catch Zstd.decompress(UnknownSizeFrame, UnknownSize - 1) into limitError
    Swag.require(limitError.value() is Errors.UnsupportedFormatError)
    var overlapError: Swag.Error
    discard catch Zstd.decompressInto(frames.toSlice(), frames.toSlice()) into overlapError
    Swag.require(overlapError.value() is Errors.BadParameterError)
}

#test
{
    var data: Array!{u8}
    data.resize(262145)
    fillLetters(data.toSlice()[until 131072])
    Memory.set(data.storage() + 131072, 0xC7, data.count - 131072)
    for count in [0_u64, 1, 255, 256, 65791, 65792, 131072, 131073, data.count]
    {
        let input = data.toSlice()[until count]
        let frame = Zstd.compress(input)
        let plain = expect Zstd.decompress(frame.toSlice(), count)
        Swag.require(Slice.equals(plain.toSlice(), input))
    }
}

#test
{
    var input: [65536] u8
    var random = 17_u32
    for index in input.count
    {
        random       ^= random << 13
        random       ^= random >> 17
        random       ^= random << 5
        input[index] = Math.byteAt(random, 0)
    }

    for size in [511_u64, 512, 513, 520, 1023, 1024, 1025, 4096, cast(u64, input.count)]
    {
        let source  = input[until size]
        let packed  = Zstd.compress(source, .Fast)
        let decoded = expect Zstd.decompress(packed.toSlice(), size)
        Swag.require(Slice.equals(decoded.toSlice(), source))
    }
}

#test
{
    const DictionaryHeader: [?] u8 = [0x28, 0xB5, 0x2F, 0xFD, 0x21, 7, 0, 1, 0, 0]
    var error: Swag.Error
    discard catch Zstd.decompress(DictionaryHeader, 0) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

#test
{
    var input: [16384] u8
    fillLetters(input)
    for ref byte in input
    {
        deref byte += 0x30
    }

    // The highest symbol is above 128, requiring FSE-coded Huffman weights.
    let fast     = Zstd.compress(input)
    let balanced = Zstd.compress(input, .Balanced)
    Swag.require(balanced.count < fast.count)
    let decoded = expect Zstd.decompress(balanced.toSlice(), input.count)
    Swag.require(Slice.equals(decoded.toSlice(), input))
}

#test
{
    const Prefix      = "record:value"
    const RecordBytes = Prefix.count + 4
    var input: Array!{u8}
    input.resize(128 * 1024)
    var random = 17_u32
    for record in input.count / RecordBytes
    {
        let start = record * RecordBytes
        Memory.copy(input.storage() + start, Prefix.buffer, Prefix.count)
        random ^= random << 13
        random ^= random >> 17
        random ^= random << 5
        for byte in 4
        {
            input[start + Prefix.count + byte] = Math.byteAt(random, byte)
        }
    }

    let balanced = Zstd.compress(input.toSlice(), .Balanced)
    let compact  = Zstd.compress(input.toSlice(), .Compact)
    Swag.require(compact.count < balanced.count)
    let decoded = expect Zstd.decompress(compact.toSlice(), input.count)
    Swag.require(Slice.equals(decoded.toSlice(), input.toSlice()))
}

#test
{
    const BlockBytes = 128_u64 * 1024
    var input: Array!{u8}
    input.resize(2 * BlockBytes)
    var random = 17_u32
    for index in BlockBytes
    {
        random       ^= random << 13
        random       ^= random >> 17
        random       ^= random << 5
        input[index] = Math.byteAt(random, 0)
    }

    Memory.copy(input.storage() + BlockBytes, input.storage(), BlockBytes)

    // The second block is a match beyond the short match window.
    let packed = Zstd.compress(input.toSlice(), .Compact)
    Swag.require(packed.count < 3 * BlockBytes / 2)
    let decoded = expect Zstd.decompress(packed.toSlice(), input.count)
    Swag.require(Slice.equals(decoded.toSlice(), input.toSlice()))
}

#test
{
    const BlockBytes = 24_u64
    const Original   = "01234567abcdefghijklmnop"
    const Partial    = "01234567ABCDEFGHIJKLMNOP"
    var input: Array!{u8}
    input.add(Original)
    input.add(Partial)
    input.add(Original)

    var finder: Zstd.FrameMatchFinder
    finder.init(input.count)
    discard finder.find(input.storage(), 0, 0, BlockBytes)
    finder.blockStart = BlockBytes
    let short = finder.find(input.storage() + BlockBytes, 0, 0, BlockBytes)
    Swag.require(short.distance == BlockBytes and short.length == 8)

    // Both positions have the same prefix; only the older one matches the entire block.
    finder.blockStart = 2 * BlockBytes
    let long = finder.find(input.storage() + 2 * BlockBytes, 0, 0, BlockBytes)
    Swag.require(long.distance == 2 * BlockBytes and long.length == BlockBytes)
}

#test
{
    const PositionCycle = 1_u64 << (Zstd.CompactWindowLog + 1)
    const BlockStart    = PositionCycle + 8
    const Word          = "ABCDEFGH"
    var input: Array!{u8}
    input.resize(BlockStart + Word.count)
    Memory.copy(input.storage(), Word.buffer, Word.count)
    Memory.copy(input.storage() + BlockStart, Word.buffer, Word.count)

    var finder: Zstd.FrameMatchFinder
    finder.init(input.count)
    discard finder.find(input.storage(), 0, 0, Word.count)
    finder.blockStart = BlockStart

    // The stale position has the same hash tag but wraps to a different word.
    let match = finder.find(input.storage() + BlockStart, 0, 0, Word.count)
    Swag.require(not match.length)
}

#test
{
    const ChunkBytes = 1024_u64 * 1024
    var input: Array!{u8}
    input.resize(2 * ChunkBytes + 137)
    var bytes = input.toSlice()
    Memory.set(bytes.buffer, 0x37, ChunkBytes)
    Memory.set(bytes.buffer + ChunkBytes, 0x73, ChunkBytes)
    fillLetters(bytes[2 * ChunkBytes to])

    var expected: Array!{u8}
    for first in [0_u64, ChunkBytes, 2 * ChunkBytes]
    {
        let chunk = bytes[first until Math.min(first + ChunkBytes, bytes.count)]
        let frame = Zstd.compress(chunk, .Balanced)
        expected.add(frame.toSlice())
    }

    var parallelAllocator: Swag.Allocator
    parallelAllocator.setup()
    defer parallelAllocator.releaseAll()
    let parallelBacking: Swag.IAllocator = ref parallelAllocator
    Memory.withAllocator(parallelBacking)
    {
        let packedFrames = Zstd.compressParallel(bytes, .Balanced)
        Swag.require(Slice.equals(packedFrames.toSlice(), expected.toSlice()))
    }

    var packed  = Zstd.compressParallel(bytes, .Balanced)
    let decoded = expect Zstd.decompress(packed.toSlice(), input.count)
    Swag.require(Slice.equals(decoded.toSlice(), bytes))

    var output: Array!{u8}
    output.resize(input.count + 2)
    output[0] = 0xA5
    output[output.count - 1] = 0x5A
    let written = expect Zstd.decompressInto(output.toSlice()[1 until input.count + 1], packed.toSlice())
    Swag.require(written == input.count)
    Swag.require(Slice.equals(output.toSlice()[1 until input.count + 1], bytes))

    var limited: Swag.Error
    discard catch Zstd.decompressInto(output.toSlice()[1 until input.count], packed.toSlice()) into limited
    Swag.require(limited.value() is Errors.UnsupportedFormatError)
    var ownedLimit: Swag.Error
    discard catch Zstd.decompress(packed.toSlice(), input.count - 1) into ownedLimit
    Swag.require(ownedLimit.value() is Errors.UnsupportedFormatError)

    // The advertised 8 MiB cannot come from a one-byte run-length block.
    const OversizedFrame: [?] u8 = [0x28, 0xB5, 0x2F, 0xFD, 0x80, 0x38, 0, 0, 0x80, 0, 11, 0, 0, 0x37]
    var oversized: Swag.Error
    discard catch Zstd.decompress(OversizedFrame, 32 * ChunkBytes) into oversized
    Swag.require(oversized.value() is Errors.InvalidFormatError)

    packed[packed.count - 1] ^= 1
    var corrupt: Swag.Error
    discard catch Zstd.decompressInto(output.toSlice()[1 until input.count + 1], packed.toSlice()) into corrupt
    Swag.require(corrupt.value() is Errors.InvalidFormatError)
    var ownedCorrupt: Swag.Error
    discard catch Zstd.decompress(packed.toSlice(), input.count) into ownedCorrupt
    Swag.require(ownedCorrupt.value() is Errors.InvalidFormatError)
    Swag.require(output[0] == 0xA5 and output[output.count - 1] == 0x5A)
    packed[packed.count - 1] ^= 1

    let chunk  = bytes[until ChunkBytes]
    let single = Zstd.compress(chunk)
    let small  = Zstd.compressParallel(chunk)
    Swag.require(Slice.equals(small.toSlice(), single.toSlice()))

    packed.add(Skippable)
    packed.add(single.toSlice())
    output.resize(input.count + ChunkBytes)
    let complete = expect Zstd.decompressInto(output.toSlice(), packed.toSlice())
    Swag.require(complete == output.count)
    Swag.require(Slice.equals(output.toSlice()[until input.count], bytes))
    Swag.require(Slice.equals(output.toSlice()[input.count to], chunk))

    let serial = Zstd.compress(bytes, .Balanced)
    var scratch: Swag.ScratchAllocator
    scratch.setCapacity(4096, unwrap Swag.getContext().allocator)
    defer scratch.release()
    let allocator: Swag.IAllocator = ref scratch
    Memory.withAllocator(allocator)
    {
        let fallback = Zstd.compressParallel(bytes, .Balanced)
        Swag.require(Slice.equals(fallback.toSlice(), serial.toSlice()))
        let owned = expect Zstd.decompress(packed.toSlice(), output.count)
        Swag.require(Slice.equals(owned.toSlice(), output.toSlice()))
    }
}

#test
{
    var input: Array!{u8}
    var frequency = 1_u32
    var next      = 1_u32
    for symbol in 18
    {
        let bytes = input.emplaceAddress(frequency)
        Memory.set(bytes, cast(u8, symbol), frequency)
        let following = frequency + next
        frequency = next
        next      = following
    }

    // A Fibonacci distribution creates an unlimited tree deeper than 11 bits.
    var encoder: Zstd.HuffmanEncoder
    var encoded: Array!{u8}
    Swag.require(encoder.write(ref encoded, input.toSlice()))
    var decoder: Zstd.LiteralDecoder
    let section = expect decoder.decode(encoded.toSlice(), input.count)
    Swag.require(section.consumed == encoded.count and Slice.equals(section.literals, input.toSlice()))
}

#test
{
    // Compare grouped writes with the same bits written in pieces at every starting width.
    for prefixBits in 32
    {
        let prefix  = cast(u32, prefixBits)
        let initial = 0x7DF3C9C5_u32 & ((1_u32 << prefix) - 1)
        for groupBits in 57
        {
            let count = cast(u32, groupBits)
            let value = 0x00F9F37DA4E6C7A5_u64 & ((1_u64 << count) - 1)
            var split, grouped: Zstd.ReverseWriter
            var first, second:  Array!{u8}
            split.write(ref first, initial, prefix)
            split.write(ref first, cast #wrap (u32, value), Math.min(count, 32_u32))
            if count > 32
            {
                split.write(ref first, cast(u32, value >> 32), count - 32)
            }

            split.finish(ref first)

            grouped.write(ref second, initial, prefix)
            grouped.writeWide(ref second, value, count)
            grouped.finish(ref second)
            Swag.require(Slice.equals(first.toSlice(), second.toSlice()))
        }
    }
}

#test
{
    var table: Zstd.HuffmanTable
    discard expect table.read([129_u8, 0x21])

    // The four streams contain 33, 33, 33, and 30 one-bit codes.
    var streams: Array!{u8}
    streams.add([5_u8, 0, 5, 0, 5, 0])
    for 3
    {
        streams.add([255_u8, 255, 255, 255, 3])
    }

    streams.add([255_u8, 255, 255, 127])
    var output: [129] u8
    Memory.set(ref output[0], 255, output.count)
    expect table.decodeFour(output, streams.toSlice())
    for symbol in output
    {
        Swag.require(symbol == 0)
    }

    // Move the final stream's end marker back one bit while retaining its size.
    streams[streams.count - 1] >>= 1
    var truncated: Swag.Error
    catch table.decodeFour(output, streams.toSlice()) into truncated
    Swag.require(truncated.value() is Errors.InvalidFormatError)
}

#test
{
    const BlockBytes = 128_u64 * 1024
    var data: Array!{u8}
    data.resize(2 * BlockBytes)

    var random = 117_u32
    for index in BlockBytes
    {
        random      ^= random << 13
        random      ^= random >> 17
        random      ^= random << 5
        data[index] = Math.byteAt(random, 0)
    }

    // The short distance-four match is considered and the first block is stored.
    Memory.copy(data.storage() + 4, data.storage(), 4)
    const Pattern: [4] u8 = ['W', 'X', 'Y', 'Z']
    for index in BlockBytes until data.count
    {
        data[index] = Pattern[index & 3]
    }

    const FrameHeaderBytes = 10
    const BlockHeaderBytes = 3
    let packed = Zstd.compress(data.toSlice(), .Compact)
    Swag.require(((packed[FrameHeaderBytes] >> 1) & 3) == 0)
    Swag.require(((packed[FrameHeaderBytes + BlockHeaderBytes + BlockBytes] >> 1) & 3) == 2)

    let decoded = expect Zstd.decompress(packed.toSlice(), data.count)
    Swag.require(Slice.equals(decoded.toSlice(), data.toSlice()))
}

// A mixed batch compacts upper-bound slots without overwriting the caller's unused capacity.
#[Swag.TestTag("stress")]
#test
{
    const Period    = "swag-zstd-"
    const Count     = 32_u64
    const TailBytes = 257_u64
    const Suffix    = "known frame"
    let known = Zstd.compress(Suffix)
    var frames:   Array!{u8}
    var expected: Array!{u8}
    var piece = Array!{u8}.createBuffer(UnknownSize)
    for index in piece.count
    {
        piece[index] = Period[index % Period.count]
    }

    var badChecksum: u64
    for index in Count
    {
        frames.add(UnknownSizeFrame)
        expected.add(piece.toSlice())
        if index == 3
        {
            badChecksum = frames.count - 1
        }

        if index % 8 == 3
        {
            frames.add(known.toSlice())
            expected.add(Suffix)
        }

        if index == 15
        {
            frames.add(Skippable)
        }
    }

    let owned = expect Zstd.decompress(frames.toSlice(), expected.count)
    Swag.require(Slice.equals(owned.toSlice(), expected.toSlice()))

    var output = Array!{u8}.createBuffer(expected.count + TailBytes)
    Memory.set(output.storage(), 0xA7, output.count)
    let written = expect Zstd.decompressInto(output.toSlice(), frames.toSlice())
    Swag.require(written == expected.count)
    Swag.require(Slice.equals(output.toSlice()[until written], expected.toSlice()))
    for byte in output.toSlice()[written to]
    {
        Swag.require(byte == 0xA7)
    }

    var limited: Swag.Error
    discard catch Zstd.decompressInto(output.toSlice()[until expected.count - 1], frames.toSlice()) into limited
    Swag.require(limited.value() is Errors.UnsupportedFormatError)

    frames[badChecksum] ^= 1
    var corrupt: Swag.Error
    discard catch Zstd.decompress(frames.toSlice(), expected.count) into corrupt
    Swag.require(corrupt.value() is Errors.InvalidFormatError)
    var borrowedCorrupt: Swag.Error
    discard catch Zstd.decompressInto(output.toSlice(), frames.toSlice()) into borrowedCorrupt
    Swag.require(borrowedCorrupt.value() is Errors.InvalidFormatError)
}

// Raw and run-length blocks declare exact sizes even when their frame header omits one.
#[Swag.TestTag("stress")]
#test
{
    const BlockBytes     = 64_u64 * 1024
    const ChunkCount     = 22_u64
    const PlainSize      = ChunkCount * BlockBytes
    const Header: [?] u8 = [0x28, 0xB5, 0x2F, 0xFD, 0, 0x38]
    var frames: Array!{u8}
    var plain = Array!{u8}.createBuffer(PlainSize)
    for index in ChunkCount
    {
        let start = index * BlockBytes
        let value = cast(u8, 17 + index)
        Memory.set(plain.storage() + start, value, BlockBytes)

        frames.add(Header)
        let rle   = (index & 1) != 0
        let block = (BlockBytes << 3) | (rle ? 3 : 1)
        for byte in 3
        {
            frames.add(Math.byteAt(block, byte))
        }

        if rle
        {
            frames.add(value)
        }
        else
        {
            frames.add(plain.toSlice()[start until start + BlockBytes])
        }
    }

    var output = Array!{u8}.createBuffer(PlainSize + 17)
    Memory.set(output.storage() + PlainSize, 0x73, 17)
    let written = expect Zstd.decompressInto(output.toSlice(), frames.toSlice())
    Swag.require(written == PlainSize)
    Swag.require(Slice.equals(output.toSlice()[until PlainSize], plain.toSlice()))
    for byte in output.toSlice()[PlainSize to]
    {
        Swag.require(byte == 0x73)
    }
}

#test
{
    const PositionCycle = 1024_u64 * 1024
    const BlockStart    = PositionCycle + 8
    const Word          = "ABCD"
    const Alias         = "XBCD"
    var input = Array!{u8}.createBuffer(BlockStart + Word.count)
    Memory.copy(input.storage(), Word.buffer, Word.count)
    Memory.copy(input.storage() + PositionCycle, Alias.buffer, Alias.count)
    Memory.copy(input.storage() + BlockStart, Word.buffer, Word.count)

    var finder: Zstd.FrameMatchFinder
    finder.init(input.count)
    discard finder.find(input.storage(), 0, 0, Word.count)
    finder.blockStart = BlockStart

    // The short position wraps to bytes with the same tag and a different prefix.
    let match = finder.find(input.storage() + BlockStart, 0, 0, Word.count)
    Swag.require(not match.length)
}

const PairSymbols = [0_u32, 0, 10, 11, 1, 5, 1, 0, 11, 3]

func writePairedLiteralStream(packed: *Array!{u8}, start, count: u64)
{
    var writer: Zstd.ReverseWriter
    for reverseIndex in count
    {
        let index  = start + count - 1 - reverseIndex
        let symbol = PairSymbols[index % PairSymbols.count]
        let code   = symbol == 10 ? 0_u32 : 1_u32
        writer.write(packed, code, Math.min(symbol + 1, 11_u32))
    }

    writer.finish(packed)
}

#test
{
    var table: Zstd.HuffmanTable

    // Codes range from one bit to eleven, so some prefixes produce a single symbol.
    discard expect table.read([138_u8, 0xBA, 0x98, 0x76, 0x54, 0x32, 0x10])

    for size in [8191_u64, 8195]
    {
        let segment = (size + 3) / 4
        let tail    = size - segment * 3
        var streams: Array!{u8}
        streams.resize(6)
        for stream in 3
        {
            let start = streams.count
            writePairedLiteralStream(ref streams, stream * segment, segment)
            let bytes = cast(u32, streams.count - start)
            streams[2 * stream]     = Math.byteAt(bytes, 0)
            streams[2 * stream + 1] = Math.byteAt(bytes, 1)
        }

        let fourth = streams.count
        writePairedLiteralStream(ref streams, 3 * segment, tail)

        var output = Array!{u8}.createBuffer(size + 2)
        output[0]        = 0xDF
        output[size + 1] = 0xFC
        let plain = output.toSlice()[1 until size + 1]
        expect table.decodeFour(plain, streams.toSlice())
        for byte, index in plain
        {
            Swag.require(byte == PairSymbols[index % PairSymbols.count])
        }

        Swag.require(output[0] == 0xDF and output[size + 1] == 0xFC)

        streams.resize(fourth)
        writePairedLiteralStream(ref streams, 3 * segment, tail - 1)
        var truncated: Swag.Error
        catch table.decodeFour(plain, streams.toSlice()) into truncated
        Swag.require(truncated.value() is Errors.InvalidFormatError)
    }
}

#[Swag.TestTag("stress")]
#test
{
    const Period = 3_u64 * 1024 * 1024
    var data   = Array!{u8}.createBuffer(2 * Period + 37)
    var random = 17_u32
    for index in Period
    {
        random      ^= random << 13
        random      ^= random >> 17
        random      ^= random << 5
        data[index] = Math.byteAt(random, 0)
    }

    Memory.copy(data.storage() + Period, data.storage(), Period)
    Memory.copy(data.storage() + 2 * Period, data.storage(), 37)
    for level in [Zstd.CompressionLevel.Compact, .BestCompression]
    {
        let packed = Zstd.compress(data.toSlice(), level)
        Swag.require(packed.count < Period + 128 * 1024)
        let decoded = expect Zstd.decompress(packed.toSlice(), data.count)
        Swag.require(Slice.equals(decoded.toSlice(), data.toSlice()))
    }

    let packed  = Zstd.compressParallel(data.toSlice(), .BestCompression)
    let decoded = expect Zstd.decompress(packed.toSlice(), data.count)
    Swag.require(Slice.equals(decoded.toSlice(), data.toSlice()))
}

#test
{
    const Block  = "ABCDabcdefghijklmnop"
    const Anchor = 4_u64
    var input: Array!{u8}
    input.add(Block)
    input.add(Block)

    // Index only the longer prefix after the first four bytes.
    for start in [0_u64, 2, Anchor]
    {
        var finder: Zstd.FrameMatchFinder
        finder.init(input.count)
        discard finder.find(input.storage(), Anchor, Anchor, Block.count)
        finder.blockStart = Block.count
        let match = finder.find(input.storage() + Block.count, start, Anchor, Block.count)
        Swag.require(match.at == start and match.distance == Block.count and match.length == Block.count - start)
    }
}
