#global #[Swag.StrictSafety]
#global public
#global namespace Compress

using Core.Errors

// Deflate with a 32 KiB window, announcing the default level.
private const ZLibHeader = [0x78_u8, 0x9C]

// Compresses and decompresses zlib streams (RFC 1950).
//
// A zlib stream is Deflate data framed by a two-byte header and a big-endian Adler-32
// checksum of the uncompressed bytes. One `ZLib` keeps a [[Core.Compress.Deflate]] and an
// [[Core.Compress.Inflate]] and reuses them across calls.
//
// ```swag
// var zlib: Compress.ZLib
// let packed   = try zlib.compress("hello, hello, hello")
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

// Owns consecutive byte ranges of one complete zlib stream.
#[Swag.Opaque, Swag.NoCopy]
struct ZLibChunks
{
    private
    {
        parts: Array!{Array!{u8}}
    }
}

impl ZLibChunks
{
    // Returns the number of ordered parts. A moved part keeps its position.
    mtd const count()->u64 => .parts.count

    // Returns the total bytes in the parts still owned by this stream.
    mtd const byteCount()->u64
    {
        var result: #returntype
        for index in .parts.count
        {
            result += .parts[index].count
        }

        return result
    }

    // Moves the bytes at `index` into the result and leaves an empty part at that position.
    mtd movePart(index: u64)->Array!{u8}
        where ends me
    {
        Swag.assert(index < .parts.count)
        var part: #returntype
        swap(ref part, ref .parts[index])
        return part
    }

    // Moves the remaining parts into one byte array in stream order.
    mtd moveToArray()->Array!{u8}
        where ends me
    {
        if .parts.count == 1
        {
            return #move .parts[0]
        }

        var result: #returntype
        result.reserve(.byteCount())
        for index in .parts.count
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
    mtd compress(buffer: [..] const u8, level = Deflate.CompressionLevel.Default)->Array!{u8} fail
    {
        return try .compress(buffer, level, .Default)
    }

    // Compresses `buffer` using the given Deflate strategy.
    //
    // The header announces the default level. Decoders treat that field as informational.
    mtd compress(buffer: [..] const u8, level: Deflate.CompressionLevel, strategy: Deflate.CompressionStrategy)->Array!{u8} fail
    {
        var result: #returntype

        result.add(ZLibHeader)

        .encoder.init(level, strategy)
        try .encoder.compress(ref result, buffer)

        appendZLibTrailer(ref result, .encoder.adler.value())

        return result
    }

    // Compresses a buffer into ordered parts of one zlib stream using the default Deflate strategy.
    mtd compressParallelChunks(buffer: [..] const u8, level = Deflate.CompressionLevel.Default)->ZLibChunks fail
    {
        var result = try .compressParallelChunks(buffer, level, .Default)
        return #move result
    }

    // Compresses a buffer into ordered parts of one zlib stream using the runtime worker pool.
    //
    // Large inputs use independent Deflate fragments at fixed input-size boundaries. Small inputs
    // use one part as in [[Core.Compress.ZLib.compress]].
    // The compressed bytes can differ from the serial form. Both streams decode to `buffer`.
    // All fragments use the same compression `level` and `strategy`.
    mtd compressParallelChunks(buffer: [..] const u8, level: Deflate.CompressionLevel, strategy: Deflate.CompressionStrategy)->ZLibChunks fail
    {
        if buffer.count > Swag.U32.Max
        {
            fail Errors.UnsupportedFormatError{}
        }

        var result: #returntype
        let count = deflateFragmentCount(buffer.count)
        if count == 1
        {
            result.parts.add(#move try .compress(buffer, level, strategy))
            return #move result
        }

        result.parts.resize(count)
        result.parts[0].add(ZLibHeader)
        try encodeDeflateFragments(ref result.parts, buffer, level, strategy, count)

        appendZLibTrailer(ref result.parts[count - 1], Hash.Adler32.compute(buffer))
        return #move result
    }

    // Decompresses the zlib stream in `buffer` and returns its content.
    //
    // A non-zero `hintSize` reserves that many output bytes up front, which avoids reallocations
    // when the uncompressed size is known. `maxOutputSize` limits the bytes the call may produce;
    // the hint must not exceed that limit. Fails with [[Core.Errors.InvalidFormatError]] for a
    // malformed stream or a checksum mismatch, and with [[Core.Errors.UnsupportedFormatError]]
    // for a preset dictionary, a window larger than 32 KiB, or output beyond the limit.
    mtd decompress(buffer: [..] const u8, hintSize: u64 = 0, maxOutputSize: u64 = Swag.U64.Max)->Array!{u8} fail
        where .decoder.stream.stream keeps buffer
    {
        var result: #returntype
        try .decompress(ref result, buffer, hintSize, maxOutputSize)
        return result
    }

    // Returns the content of a damaged zlib stream up to the point where it can no longer be read.
    //
    // `limit` bounds the returned bytes. A stream whose header is damaged has no readable content.
    // The result does not tell whether the stream is damaged: call [[Core.Compress.ZLib.decompress]] first.
    mtd decompressPrefix(buffer: [..] const u8, limit: u64)->Array!{u8}
        where .decoder.stream.stream keeps buffer
    {
        discard catch readZLibHeader(buffer) { return {} }
        return .decoder.decompressPrefix(buffer[ZLibHeader.count to], limit)
    }

    // Writes the decompressed zlib stream into a caller's fixed-size `output` slice.
    //
    // Returns the number of bytes written. The input and output storage must be disjoint.
    // The call can modify `output` before failing. An undersized slice fails with
    // [[Core.Errors.UnsupportedFormatError]]. Invalid streams have the same errors
    // as [[Core.Compress.ZLib.decompress]].
    mtd decompressInto(output: [..] u8, buffer: [..] const u8)->u64 fail
        where .decoder.stream.stream keeps buffer
    {
        if lzBuffersOverlap(output, buffer)
        {
            fail BadParameterError{}
        }

        var result = FixedOutput{bytes: output}
        try .readStream(ref result, buffer, try readZLibHeader(buffer), output.count)
        return result.count
    }

    // Appends the decompressed zlib stream in `buffer` to `output`.
    //
    // `buffer` must come from separate storage. `hintSize` and `maxOutputSize` count only
    // appended bytes. On failure, `output` retains its original bytes and count. The call
    // can reallocate the destination, invalidating borrowed views even on failure.
    mtd decompress(output: *Array!{u8}, buffer: [..] const u8, hintSize: u64 = 0, maxOutputSize: u64 = Swag.U64.Max) fail
        where .decoder.stream.stream keeps buffer
        where ends output
        where output apart from buffer, me
    {
        if overlapsStorage(output, buffer)
        {
            fail BadParameterError{}
        }

        let winSize = try readZLibHeader(buffer)
        let start   = output.count
        if hintSize > maxOutputSize or hintSize > Swag.U64.Max - start
        {
            fail UnsupportedFormatError{"inflate output exceeds the configured limit"}
        }

        defer #fail output.truncate(start)
        if hintSize
        {
            output.grow(start + hintSize)
        }

        try .readStream(output, buffer, winSize, maxOutputSize)
    }

    private mtd readStream!{Output}(output: *Output, buffer: [..] const u8, winSize: u32, maxOutputSize: u64) fail
        where .decoder.stream.stream keeps buffer
        where ends output
        where output apart from buffer, me
    {
        try .decoder.decompressBlocks(output, buffer[ZLibHeader.count to], winSize, maxOutputSize, computeAdler: true)

        // The Adler-32 trailer follows the Deflate data at the next byte boundary, which inflate
        // may have read past.
        .decoder.stream.discardToNextByte()
        .decoder.stream.revert()
        let trailer = ZLibHeader.count + .decoder.stream.bytePosition()
        if trailer > buffer.count or buffer.count - trailer < 4
        {
            fail InvalidFormatError{"truncated checksum"}
        }

        let checksum = Math.readBigEndian!{u32}(buffer, trailer)
        if checksum != .decoder.adler.value()
        {
            fail InvalidFormatError{"invalid checksum"}
        }
    }
}

private func appendZLibTrailer(result: *Array!{u8}, checksum: u32)
{
    var trailer: [4] u8
    Math.writeBigEndian!{u32}(trailer, 0, checksum)
    result.add(trailer)
}

// Checks the header of a zlib stream and returns the size of its window.
private func readZLibHeader(buffer: [..] const u8)->u32 fail
{
    if buffer.count < ZLibHeader.count + 4
    {
        fail InvalidFormatError{"invalid format"}
    }

    // CMF: the compression method (8 is Deflate) and the base-2 logarithm of the window size.
    let cmf = cast(u32, buffer[0])
    if cmf & 0xF != 8
    {
        fail InvalidFormatError{"invalid compression method"}
    }

    let windowBits = (cmf >> 4) + 8
    if windowBits > 15
    {
        fail UnsupportedFormatError{"unsupported window size"}
    }

    // FLG: the header check bits, the preset dictionary flag, and the informative level.
    let flg = cast(u32, buffer[1])
    if ((cmf << 8) | flg) % 31
    {
        fail InvalidFormatError{"invalid header"}
    }

    if flg & 0x20
    {
        fail UnsupportedFormatError{"unsupported dictionary"}
    }

    return 1_u32 << windowBits
}
