#global if #command == Swag.CompilerCommand.Test
#global private

using Core.Compress

const Sample = "abcabcabcabcabcabcabcabcabcabcabcabcabcabcabc12345"

// Blocks emitted by LZ4_compress_default and snappy_compress, respectively.
const Lz4Block:    [?] u8 = [63, 'a', 'b', 'c', 3, 0, 23, 80, '1', '2', '3', '4', '5']
const SnappyBlock: [?] u8 = [50, 8, 'a', 'b', 'c', 166, 3, 0, 16, '1', '2', '3', '4', '5']

#test
{
    let expected      = cast([..] const u8, Sample)
    let lz4Decoded    = expect Lz4.decompress(Lz4Block, expected.count)
    let snappyDecoded = expect Snappy.decompress(SnappyBlock)
    Swag.require(Slice.equals(lz4Decoded.toSlice(), expected))
    Swag.require(Slice.equals(snappyDecoded.toSlice(), expected))

    var output: [Sample.count + 2] u8
    output[0] = 0xA5
    output[Sample.count + 1] = 0xA5
    expect Lz4.decompressInto(output[1 until Sample.count + 1], Lz4Block)
    Swag.require(Slice.equals(output[1 until Sample.count + 1], expected))
    let written = expect Snappy.decompressInto(output[1 to], SnappyBlock)
    Swag.require(written == expected.count and Slice.equals(output[1 until written + 1], expected))
    Swag.require(output[0] == 0xA5 and output[Sample.count + 1] == 0xA5)
}

#test
{
    // The short-sequence copies can write ahead within the destination slice.
    const Block: [?] u8 = [0xC4, 'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 8, 0,
                           0xF0, 1, '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'A', 'B', 'C', 'D', 'E', 'F']
    const Expected = "abcdefghijklefghijkl0123456789ABCDEF"
    var output: [Expected.count + 2] u8
    output[0] = 0xA5
    output[Expected.count + 1] = 0xA5
    let target = output[1 until Expected.count + 1]
    expect Lz4.decompressInto(target, Block)
    Swag.require(Slice.equals(target, cast([..] const u8, Expected)))
    Swag.require(output[0] == 0xA5 and output[Expected.count + 1] == 0xA5)
}

#test
{
    // Literal lengths, varint widths, and window boundaries all use different encodings.
    const Sizes = [0_u64, 1, 4, 5, 12, 13, 15, 19, 59, 60, 61, 63, 64, 65, 127, 128, 255, 256, 270, 4095, 4096, 4097, 8191, 8192, 8193, 12288, 16384, 16385, 65535, 65536, 65537, 131137]
    var data: Array!{u8}
    data.resize(131137)

    var random = 117_u32
    for index in data.count
    {
        random      ^= random << 13
        random      ^= random >> 17
        random      ^= random << 5
        data[index] = Math.byteAt(random, 0)
    }

    for size in Sizes
    {
        checkRoundTrip(data.toSlice()[until size])
    }

    for distance in 1_u64 to 17_u64
    {
        for index in data.count
        {
            data[index] = cast(u8, index % distance)
        }

        checkRoundTrip(data.toSlice())
    }
}

func checkRoundTrip(input: [..] const u8)
{
    let lz4Packed  = expect Lz4.compress(input)
    let lz4Decoded = expect Lz4.decompress(lz4Packed.toSlice(), input.count)
    Swag.require(Slice.equals(lz4Decoded.toSlice(), input))

    let lz4FastPacked  = expect Lz4.compressFast(input)
    let lz4FastDecoded = expect Lz4.decompress(lz4FastPacked.toSlice(), input.count)
    Swag.require(Slice.equals(lz4FastDecoded.toSlice(), input))

    let lz4FastestPacked  = expect Lz4.compressFastest(input)
    let lz4FastestDecoded = expect Lz4.decompress(lz4FastestPacked.toSlice(), input.count)
    Swag.require(Slice.equals(lz4FastestDecoded.toSlice(), input))

    let compact        = expect Lz4.compressCompact(input)
    let compactDecoded = expect Lz4.decompress(compact.toSlice(), input.count)
    Swag.require(Slice.equals(compactDecoded.toSlice(), input))

    let snappyPacked  = expect Snappy.compress(input)
    let snappyDecoded = expect Snappy.decompress(snappyPacked.toSlice(), input.count)
    Swag.require(Slice.equals(snappyDecoded.toSlice(), input))

    let snappyFastPacked  = expect Snappy.compressFast(input)
    let snappyFastDecoded = expect Snappy.decompress(snappyFastPacked.toSlice(), input.count)
    Swag.require(Slice.equals(snappyFastDecoded.toSlice(), input))

    let snappyFastestPacked  = expect Snappy.compressFastest(input)
    let snappyFastestDecoded = expect Snappy.decompress(snappyFastestPacked.toSlice(), input.count)
    Swag.require(Slice.equals(snappyFastestDecoded.toSlice(), input))
}

#test
{
    const HistorySize = 32768
    const ChunkSize   = 16
    const ChunkCount  = 1024
    var data: Array!{u8}
    data.resize(HistorySize + ChunkSize * ChunkCount)

    // Start with a literal-heavy prefix, then reuse short chunks at scattered offsets.
    var random = 117_u32
    for index in HistorySize
    {
        random      ^= random << 13
        random      ^= random >> 17
        random      ^= random << 5
        data[index] = Math.byteAt(random, 0)
    }

    for index in ChunkCount
    {
        let start = ((index * 197) & 2047) * ChunkSize
        Memory.copy(data.storage() + HistorySize + index * ChunkSize, data.storage() + start, ChunkSize)
    }

    let fast    = expect Lz4.compress(data.toSlice())
    let compact = expect Lz4.compressCompact(data.toSlice())
    let decoded = expect Lz4.decompress(compact.toSlice(), data.count)
    Swag.require(compact.count < fast.count)
    Swag.require(Slice.equals(decoded.toSlice(), data.toSlice()))
}

#test
{
    // Short literals and copies can write ahead within the size declared by the block.
    const Expected = "abcdefghijklmnopqrstabcdefgh0123456789"
    var packed: Array!{u8}
    packed.add(38)
    packed.add(28)
    packed.add("abcdefgh")
    packed.add(44)
    packed.add("ijklmnopqrst")
    packed.add(30)
    packed.add(20)
    packed.add(0)
    packed.add(36)
    packed.add("0123456789")

    var output: [Expected.count + 2] u8
    output[0] = 0xA5
    output[Expected.count + 1] = 0xA5
    let written = expect Snappy.decompressInto(output[1 to], packed.toSlice())
    Swag.require(written == Expected.count)
    Swag.require(Slice.equals(output[1 until written + 1], cast([..] const u8, Expected)))
    Swag.require(output[0] == 0xA5 and output[Expected.count + 1] == 0xA5)

    packed.resize(26)
    packed[0]  = 28
    output[29] = 0xA5
    let tailWritten = expect Snappy.decompressInto(output[1 until 29], packed.toSlice())
    Swag.require(tailWritten == 28 and output[29] == 0xA5)
    Swag.require(Slice.equals(output[1 until 29], cast([..] const u8, "abcdefghijklmnopqrstabcdefgh")))
}

#test
{
    // Legal Snappy blocks may carry both short and 32-bit copy offsets.
    const ShortCopy: [?] u8 = [5, 0, 'x', 1, 1]
    let shortDecoded = expect Snappy.decompress(ShortCopy)
    Swag.require(Slice.equals(shortDecoded.toSlice(), cast([..] const u8, "xxxxx")))

    // A one-byte offset can carry high bits in the tag before another sequence.
    const PrefixHeader: [?] u8 = [0x88, 2, 0xF4, 0, 1]
    const PrefixBytes = 257
    var extended: Array!{u8}
    extended.add(PrefixHeader)
    extended.add("WXYZ")
    extended.resize(PrefixHeader.count + PrefixBytes)
    const ExtendedCopy: [?] u8 = [0x21, 1, 8, 'e', 'n', 'd']
    extended.add(ExtendedCopy)
    let decoded = expect Snappy.decompress(extended.toSlice())
    Swag.require(decoded.count == 264)
    Swag.require(Slice.equals(decoded.toSlice()[PrefixBytes to], "WXYZend"))

    var large: Array!{u8}
    const Header: [?] u8 = [0x82, 0x80, 4, 0xF8, 0, 0, 1]
    large.add(Header)
    large.resize(Header.count + 65537)
    large[Header.count] = 'x'
    const LongCopy: [?] u8 = [3, 1, 0, 1, 0]
    large.add(LongCopy)
    let largeDecoded = expect Snappy.decompress(large.toSlice())
    Swag.require(largeDecoded.count == 65538 and largeDecoded[0] == 'x' and largeDecoded[65537] == 'x')
}

#test
{
    for size in Lz4Block.count
    {
        var error: Swag.Error
        discard catch Lz4.decompress(Lz4Block[until size], Sample.count) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }

    for size in SnappyBlock.count
    {
        var error: Swag.Error
        discard catch Snappy.decompress(SnappyBlock[until size]) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }

    const Lz4ZeroOffset:      [?] u8 = [0x18, 'a', 0, 0, 0x50, 0, 0, 0, 0, 0]
    const Lz4ShortTail:       [?] u8 = [0x18, 'a', 1, 0, 0x40, 0, 0, 0, 0]
    const SnappyZeroOffset:   [?] u8 = [5, 0, 'x', 1, 0]
    const SnappySizeOverflow: [?] u8 = [0x80, 0x80, 0x80, 0x80, 0x10]
    const SnappyExtraToken:   [?] u8 = [0, 0, 'x']

    var zeroLz4, shortTail, zeroSnappy, overflow, extraToken, limit: Swag.Error
    discard catch Lz4.decompress(Lz4ZeroOffset, 18) into zeroLz4
    discard catch Lz4.decompress(Lz4ShortTail, 17) into shortTail
    discard catch Snappy.decompress(SnappyZeroOffset) into zeroSnappy
    discard catch Snappy.decompress(SnappySizeOverflow) into overflow
    discard catch Snappy.decompress(SnappyExtraToken) into extraToken
    discard catch Snappy.decompress(SnappyBlock, maxOutputSize: Sample.count - 1) into limit
    for ref error in [zeroLz4, shortTail, zeroSnappy, overflow, extraToken]
    {
        Swag.require(error.value() is Errors.InvalidFormatError)
    }

    Swag.require(limit.value() is Errors.UnsupportedFormatError)
}

#test
{
    var output: [64] u8
    var lz4Error, snappyError: Swag.Error
    catch Lz4.decompressInto(output[until Sample.count], output[1 to]) into lz4Error
    discard catch Snappy.decompressInto(output[until Sample.count], output[1 to]) into snappyError
    Swag.require(lz4Error.value() is Errors.BadParameterError)
    Swag.require(snappyError.value() is Errors.BadParameterError)
}

#test
{
    const ChunkBytes = 1024_u64 * 1024
    var data: Array!{u8}
    data.resize(4 * ChunkBytes + 17)
    for index in data.count
    {
        data[index] = cast(u8, (index >> 6) % 97)
    }

    let serial = expect Snappy.compress(data.toSlice())
    let packed = expect Snappy.compressParallel(data.toSlice())
    Swag.require(Slice.equals(serial.toSlice(), packed.toSlice()) == (Swag.workerCount() <= 1))

    var output: Array!{u8}
    output.resize(data.count + 2)
    output[0] = 13
    output[output.count - 1] = 31
    let bytes   = output.toSlice()[1 until output.count - 1]
    let written = expect Snappy.decompressInto(bytes, packed.toSlice())
    Swag.require(written == data.count and Slice.equals(bytes, data.toSlice()))
    Swag.require(output[0] == 13 and output[output.count - 1] == 31)

    let small    = data.toSlice()[until 65553]
    let direct   = expect Snappy.compress(small)
    let fallback = expect Snappy.compressParallel(small)
    Swag.require(Slice.equals(direct.toSlice(), fallback.toSlice()))
}

#[Swag.TestTag("stress")]
#test
{
    const ChunkBytes = 1024_u64 * 1024
    var data: Array!{u8}
    data.resize(4 * ChunkBytes + 17)
    var state = 0x9E3779B9_u32
    for index in data.count
    {
        state       ^= state << 13
        state       ^= state >> 17
        state       ^= state << 5
        data[index] = Math.byteAt(state, 0)
    }

    let packed = expect Snappy.compressParallel(data.toSlice())
    var output: Array!{u8}
    output.resize(data.count)
    let written = expect Snappy.decompressInto(output.toSlice(), packed.toSlice())
    Swag.require(written == data.count and Slice.equals(output.toSlice(), data.toSlice()))
}

// A Snappy match can use a four-byte offset to reach an earlier record.
#test
{
    const Period = 96_u64 * 1024
    var data: Array!{u8}
    data.resize(4 * Period)
    var random = 17_u32
    for index in Period
    {
        random      ^= random << 13
        random      ^= random >> 17
        random      ^= random << 5
        data[index] = Math.byteAt(random, 0)
    }

    for index in 1 to 3
    {
        Memory.copy(data.storage() + index * Period, data.storage(), Period)
    }

    let fast   = expect Snappy.compress(data.toSlice())
    let packed = expect Snappy.compressCompact(data.toSlice())
    Swag.require(packed.count < fast.count / 2)
    let decoded = expect Snappy.decompress(packed.toSlice(), data.count)
    Swag.require(Slice.equals(decoded.toSlice(), data.toSlice()))

    let small       = data.toSlice()[until 64 * 1024]
    let fastSmall   = expect Snappy.compress(small)
    let packedSmall = expect Snappy.compressCompact(small)
    Swag.require(Slice.equals(fastSmall.toSlice(), packedSmall.toSlice()))
}

#test
{
    const Prefix = "ABCDEFGH"
    for distance in 2_u64 to 7
    {
        for length in [15_u64, 16, 17, 31, 32, 63, 64]
        {
            let size = Prefix.count + length
            var packed: Array!{u8}
            packed.add(cast(u8, size))
            packed.add(cast(u8, (Prefix.count - 1) << 2))
            packed.add(Prefix)
            packed.add(cast(u8, ((length - 1) << 2) | 2))
            packed.add(cast(u8, distance))
            packed.add(0)

            var output: [Prefix.count + 64 + 2] u8
            output[0]        = 0x7B
            output[size + 1] = 0xDA
            let bytes = output[1 until size + 1]
            Swag.require(expect Snappy.decompressInto(bytes, packed.toSlice()) == size)
            Swag.require(Slice.equals(bytes[until Prefix.count], Prefix))
            for index in length
            {
                Swag.require(bytes[Prefix.count + index] == Prefix[Prefix.count - distance + index % distance])
            }

            Swag.require(output[0] == 0x7B and output[size + 1] == 0xDA)
        }
    }
}
