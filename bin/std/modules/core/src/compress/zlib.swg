#global public
#global namespace Compress

using Core.Errors

// Compresses and decompresses zlib streams (RFC 1950).
//
// A zlib stream is Deflate data framed by a two-byte header and a big-endian Adler-32
// checksum of the uncompressed bytes. One `ZLib` keeps a [[Core.Compress.Deflate]] and an
// [[Core.Compress.Inflate]] and reuses them across calls.
//
// ```swag
// var zlib: Compress.ZLib
// let packed   = try zlib.compress(cast(const [..] u8) "hello, hello, hello")
// let unpacked = try zlib.decompress(packed.toSlice())
// ```
#[Swag.Opaque]
struct ZLib
{
    private
    {
        decoder: Inflate     // Decompressor used by 'decompress'.
        encoder: Deflate     // Compressor used by 'compress'.
    }
}

private const MaxParallelParts = 8_u64

// Owns consecutive byte ranges of one complete zlib stream.
#[Swag.Opaque, Swag.NoCopy]
struct ZLibChunks
{
    private
    {
        parts:     [MaxParallelParts] Array!{u8}
        partCount: u64
    }
}

impl ZLibChunks
{
    // Returns the number of ordered parts. A moved part keeps its position.
    mtd const count()->u64 => .partCount

    // Returns the total bytes in the parts still owned by this stream.
    mtd const byteCount()->u64
    {
        var result: #returntype
        for index in .partCount
        {
            result += .parts[index].count
        }

        return result
    }

    // Moves the bytes at `index` into the result and leaves an empty part at that position.
    mtd movePart(index: u64)->Array!{u8}
    {
        Swag.assert(index < .partCount)
        return #move .parts[index]
    }

    // Moves the remaining parts into one byte array in stream order.
    mtd moveToArray()->Array!{u8}
    {
        if .partCount == 1
        {
            return #move .parts[0]
        }

        var result: #returntype
        result.reserve(.byteCount())
        for index in .partCount
        {
            result.add(.parts[index].toSlice())
            .parts[index].free()
        }

        return result
    }
}

impl ZLib
{
    // Compresses `buffer` with the default Deflate strategy into a new zlib stream.
    mtd compress(buffer: const [..] u8, level = Deflate.CompressionLevel.Default)->Array!{u8} fail
    {
        return try .compress(buffer, level, .Default)
    }

    // Compresses `buffer` using the given Deflate strategy.
    //
    // The header announces the default level. Decoders treat that field as informational.
    mtd compress(buffer: const [..] u8, level: Deflate.CompressionLevel, strategy: Deflate.CompressionStrategy)->Array!{u8} fail
    {
        var result: #returntype

        result.add(0x78)
        result.add(0x9C)

        .encoder.init(level, strategy)
        try .encoder.compress(&result, buffer)

        let checksum = .encoder.adler.value()
        result.add(Math.byteAt(checksum, 3))
        result.add(Math.byteAt(checksum, 2))
        result.add(Math.byteAt(checksum, 1))
        result.add(Math.byteAt(checksum, 0))

        return result
    }

    // Compresses a buffer into ordered parts of one zlib stream using the default Deflate strategy.
    mtd compressParallelChunks(buffer: const [..] u8, level = Deflate.CompressionLevel.Default)->ZLibChunks fail
    {
        var result = try .compressParallelChunks(buffer, level, .Default)
        return #move result
    }

    // Compresses a buffer into ordered parts of one zlib stream using the runtime worker pool.
    //
    // Large inputs use up to eight independent Deflate fragments. Small inputs, the stored
    // level, serial runtimes and custom allocators use one part as in [[Core.Compress.ZLib.compress]].
    // The compressed bytes can differ from the serial form. Both streams decode to `buffer`.
    // All fragments use the same compression `level` and `strategy`.
    mtd compressParallelChunks(buffer: const [..] u8, level: Deflate.CompressionLevel, strategy: Deflate.CompressionStrategy)->ZLibChunks fail
    {
        const MinimumBytes  = 4_u64 * 1024 * 1024
        const FragmentBytes = 2_u64 * 1024 * 1024
        var result:        #returntype
        let allocator = Swag.getContext().allocator
        let allocatorType: typeinfo = Swag.Allocator
        if buffer.count <= MinimumBytes or
           buffer.count > Swag.U32.Max or
           level == .NoCompression or
           not allocator or
           Swag.kindOf(allocator) != allocatorType or
           Swag.workerCount() <= 1
        {
            result.partCount = 1
            result.parts[0]  = #move try .compress(buffer, level, strategy)
            return #move result
        }

        let count = Math.min(MaxParallelParts, (buffer.count - 1) / FragmentBytes + 1)
        let chunk = (buffer.count - 1) / count + 1
        result.partCount = count
        result.parts[0].add([0x78_u8, 0x9C])
        let parts = &result.parts
        try parallel for |parts, buffer, level, strategy, count, chunk, allocator| index in count
        {
            let start = index * chunk
            let size  = Math.min(chunk, buffer.count - start)
            Memory.withAllocator(allocator)
            {
                var encoder: Deflate
                encoder.init(level, strategy, flags: .Zero)
                try encoder.compressFragment(&parts[][index], buffer[start until start + size], continued: index + 1 < count)
            }
        }

        let last     = &result.parts[count - 1]
        let checksum = Hash.Adler32.compute(buffer)
        last.add(Math.byteAt(checksum, 3))
        last.add(Math.byteAt(checksum, 2))
        last.add(Math.byteAt(checksum, 1))
        last.add(Math.byteAt(checksum, 0))
        return #move result
    }

    // Decompresses the zlib stream in `buffer` and returns its content.
    //
    // A non-zero `hintSize` reserves that many output bytes up front, which avoids reallocations
    // when the uncompressed size is known. `maxOutputSize` limits the bytes the call may produce;
    // the hint must not exceed that limit. Fails with [[Core.Errors.InvalidFormatError]] for a
    // malformed stream or a checksum mismatch, and with [[Core.Errors.UnsupportedFormatError]]
    // for a preset dictionary, a window larger than 32 KiB, or output beyond the limit.
    mtd decompress(buffer: const [..] u8, hintSize: u64 = 0, maxOutputSize: u64 = Swag.U64.Max)->Array!{u8} fail
    {
        var result: #returntype
        try .decompress(&result, buffer, hintSize, maxOutputSize)
        return result
    }

    // Writes the decompressed zlib stream into a caller's fixed-size `output` slice.
    //
    // Returns the number of bytes written. The input and output storage must be disjoint.
    // The call can modify `output` before failing. An undersized slice fails with
    // [[Core.Errors.UnsupportedFormatError]]. Invalid streams have the same errors
    // as [[Core.Compress.ZLib.decompress]].
    mtd decompressInto(output: [..] u8, buffer: const [..] u8)->u64 fail
    {
        if buffer.count and
           output.count and
           buffer.buffer < output.buffer + output.count and
           output.buffer < buffer.buffer + buffer.count
        {
            fail BadParameterError{}

            // The output limit prevents this temporary header from reallocating the slice.
        }

        var result = Array!{u8}{buffer: output.buffer, capacity: output.count}
        defer result.buffer = null
        try .decompress(&result, buffer, maxOutputSize: output.count)
        return result.count
    }

    // Appends the decompressed zlib stream in `buffer` to `result`.
    //
    // `buffer` must come from separate storage. `hintSize` and `maxOutputSize` count only
    // appended bytes. On failure, `result` retains its original bytes and count. The call
    // can reallocate the destination, invalidating borrowed views even on failure.
    mtd decompress(result: *Array!{u8}, buffer: const [..] u8, hintSize: u64 = 0, maxOutputSize: u64 = Swag.U64.Max) fail
    {
        if buffer.count and
           result.buffer and
           buffer.buffer >= result.buffer and
           buffer.buffer < result.buffer + result.capacity
        {
            fail BadParameterError{}
        }

        let start = result.count
        defer #fail result.resize(start)
        var bs = ByteStream.openRead(buffer)
        if bs.length() < 6
        {
            fail InvalidFormatError{"invalid format"}

            // CMF: the compression method (8 is Deflate) and the base-2 logarithm of the window size.
        }

        let cmf = bs.readU8()
        if cmf & 0xF != 8
        {
            fail InvalidFormatError{"invalid compression method"}
        }

        let cinfo = (cmf >> 4) & 0xF
        if cinfo > 7
        {
            fail UnsupportedFormatError{"unsupported window size"}
        }

        let winSize = 1_u32 << (cinfo + 8)

        // FLG: the header check bits, the preset dictionary flag, and the informative level.
        let flg = bs.readU8()
        if ((cast(u32, cmf) << 8) | cast(u32, flg)) % 31
        {
            fail InvalidFormatError{"invalid header"}
        }

        let fdict = (flg >> 5) & 1
        if fdict
        {
            fail UnsupportedFormatError{"unsupported dictionary"}
        }

        if hintSize > maxOutputSize or hintSize > Swag.U64.Max - start
        {
            fail UnsupportedFormatError{"inflate output exceeds the configured limit"}
        }

        if hintSize
        {
            result.grow(start + hintSize)
        }

        try .decoder.decompressBlocks(result, bs.remainingBytes(), winSize, maxOutputSize, computeAdler: true)

        // The Adler-32 trailer follows the Deflate data at the next byte boundary.
        .decoder.stream.discardToNextByte()
        let bufferedTrailerBytes = cast(u64, .decoder.stream.numBits / 8)
        if bufferedTrailerBytes < 4
        {
            let unreadBytes = .decoder.stream.size() - .decoder.stream.bytePosition()
            if unreadBytes < 4 - bufferedTrailerBytes
            {
                fail InvalidFormatError{"truncated checksum"}
            }
        }

        var adler32: u32
        .decoder.stream.read32Be(cast([*] u8, &adler32))
        if adler32 != .decoder.adler.value()
        {
            fail InvalidFormatError{"invalid checksum"}
        }
    }
}
