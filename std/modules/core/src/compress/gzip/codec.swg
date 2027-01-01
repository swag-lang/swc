#global #[Swag.StrictSafety]
#global namespace Compress
#global public

using Core.Errors

private const GzipHeader: [10] u8 = [0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 255]

// Compresses and decompresses gzip members (RFC 1952).
//
// A member frames [[Core.Compress.Deflate]] data with a header, CRC-32, and decoded size.
// One `Gzip` instance reuses its encoder and [[Core.Compress.Inflate]] across calls.
//
// ```swag
// var gzip: Compress.Gzip
// let member = try gzip.compress("one gzip member")
// let decoded = try gzip.decompress(member.toSlice(), maxOutputSize: 1024)
// ```
#[Swag.Opaque]
struct Gzip
{
    private
    {
        decoder: Inflate
        encoder: Deflate
    }
}

// Encoded ranges and checksum of a verified gzip member.
//
// Offsets are relative to the input supplied to [[Core.Compress.Gzip.decompressMember]].
struct GzipMember
{
    public
    {
        encodedSize:      u64     // Bytes consumed, including the header and trailer.
        compressedOffset: u64     // First encoded Deflate byte.
        compressedSize:   u64     // Length of the Deflate payload in bytes.
        nameOffset:       u64     // Offset of the optional original filename, zero when absent.
        nameSize:         u64     // Length of the original filename in bytes, excluding its terminator.
        crc32:            u32     // CRC-32 recorded in the verified trailer.
    }
}

impl Gzip
{
    // Compresses `buffer` into an owned gzip member without optional header fields.
    //
    // Inputs above `Swag.U32.Max` bytes fail with [[Core.Errors.UnsupportedFormatError]].
    mtd compress(buffer: [..] const u8, level = Deflate.CompressionLevel.Default)->Array!{u8} fail
    {
        return try .compress(buffer, level, .Default)
    }

    // Compresses one gzip member with the specified [[Core.Compress.Deflate.CompressionStrategy]].
    //
    // Inputs above `Swag.U32.Max` bytes fail with [[Core.Errors.UnsupportedFormatError]].
    mtd compress(buffer: [..] const u8, level: Deflate.CompressionLevel, strategy: Deflate.CompressionStrategy)->Array!{u8} fail
    {
        var result: #returntype
        result.add(GzipHeader)

        .encoder.init(level, strategy, flags: .Zero)
        try .encoder.compress(ref result, buffer)

        appendGzipTrailer(ref result, buffer)
        return result
    }

    // Compresses `buffer` into one gzip member using the runtime worker pool.
    //
    // Large inputs use independent Deflate fragments inside the member. Small inputs use
    // [[Core.Compress.Gzip.compress]].
    // The compressed member can differ from the serial form. Both forms decode to `buffer`.
    // Inputs above `Swag.U32.Max` bytes fail with [[Core.Errors.UnsupportedFormatError]].
    mtd compressParallel(buffer: [..] const u8, level = Deflate.CompressionLevel.Default)->Array!{u8} fail
    {
        if buffer.count > Swag.U32.Max
        {
            fail Errors.UnsupportedFormatError{}
        }

        let count = deflateFragmentCount(buffer.count)
        if count == 1
        {
            return try .compress(buffer, level)
        }

        var parts: Array!{Array!{u8}}
        try encodeDeflateFragments(ref parts, buffer, level, .Default, count)

        var total: u64 = GzipHeader.count + 8
        for index in count
        {
            total += parts[index].count
        }

        var result: #returntype
        result.reserve(total)
        result.add(GzipHeader)
        for index in count
        {
            result.add(parts[index].toSlice())
            parts[index].free()
        }

        appendGzipTrailer(ref result, buffer)
        return result
    }

    // Decompresses all gzip members in `buffer` into an owned array.
    //
    // The input must consist of one or more complete members. `hintSize` reserves space
    // up front and `maxOutputSize` limits the total bytes produced across all members.
    // Invalid member headers, Deflate data, CRCs, and sizes fail with
    // [[Core.Errors.InvalidFormatError]]. A hint or output beyond the limit fails with
    // [[Core.Errors.UnsupportedFormatError]].
    mtd decompress(buffer: [..] const u8, hintSize: u64 = 0, maxOutputSize: u64 = Swag.U64.Max)->Array!{u8} fail
        where .decoder.stream.stream keeps buffer
    {
        var result: #returntype
        try .decompress(ref result, buffer, hintSize, maxOutputSize)
        return result
    }

    // Decompresses all gzip members in `buffer` into `output` and returns the bytes written.
    //
    // Overlap fails with [[Core.Errors.BadParameterError]]. An undersized output fails with
    // [[Core.Errors.UnsupportedFormatError]]. The call may modify `output` before failing.
    mtd decompressInto(output: [..] u8, buffer: [..] const u8)->u64 fail
        where .decoder.stream.stream keeps buffer
    {
        if lzBuffersOverlap(output, buffer)
        {
            fail BadParameterError{}
        }

        if not buffer.count
        {
            fail InvalidFormatError{"missing gzip member"}
        }

        var result = FixedOutput{bytes: output}
        try .readMembers(ref result, buffer, output.count)
        return result.count
    }

    // Appends the content of all gzip members in `buffer` to `output`.
    //
    // `hintSize` and `maxOutputSize` apply only to appended bytes. Input overlapping the
    // array's storage fails with [[Core.Errors.BadParameterError]]. On failure the original
    // bytes and count are preserved. A growth can invalidate borrowed views even on failure.
    mtd decompress(output: *Array!{u8}, buffer: [..] const u8, hintSize: u64 = 0, maxOutputSize: u64 = Swag.U64.Max) fail
        where .decoder.stream.stream keeps buffer
        where ends output
        where output apart from buffer, me
    {
        if overlapsStorage(output, buffer)
        {
            fail BadParameterError{}
        }

        if not buffer.count
        {
            fail InvalidFormatError{"missing gzip member"}
        }

        let start = output.count
        if hintSize > maxOutputSize or hintSize > Swag.U64.Max - start
        {
            fail UnsupportedFormatError{"gzip output exceeds the configured limit"}
        }

        defer #fail output.truncate(start)
        if hintSize
        {
            output.grow(start + hintSize)
        }

        try .readMembers(output, buffer, maxOutputSize)
    }

    private mtd readMembers!{Output}(output: *Output, buffer: [..] const u8, maxOutputSize: u64) fail
        where .decoder.stream.stream keeps buffer
        where ends output
        where output apart from buffer, me
    {
        let start = output.count
        var offset: u64
        while offset < buffer.count
        {
            let member = try .readMember(output, buffer[offset to], maxOutputSize - (output.count - start), Swag.U64.Max)
            offset += member.encodedSize
        }
    }

    // Reads up to `limit` bytes of the first gzip member for format identification.
    //
    // The compressed buffer may end inside the member. An invalid or incomplete header fails
    // with [[Core.Errors.InvalidFormatError]]. Decoding can return fewer than `limit` bytes.
    // The returned prefix is unverified. Use [[Core.Compress.Gzip.decompress]] to load the file
    // and validate its data, checksum, and size.
    mtd peekMember(buffer: [..] const u8, limit: u64)->Array!{u8} fail
        where .decoder.stream.stream keeps buffer
    {
        var member: GzipMember
        let headerSize = try readGzipHeader(buffer, ref member)
        return .decoder.decompressPrefix(buffer[headerSize to], limit)
    }

    // Appends the verified content of the first gzip member in `buffer` to `output`.
    //
    // `maxOutputSize` bounds the bytes appended. `maxHeaderSize` bounds the bytes consumed
    // by the header, including optional fields. Input may continue with another member.
    // Invalid headers, Deflate data and trailers fail with [[Core.Errors.InvalidFormatError]].
    // Overlap fails with [[Core.Errors.BadParameterError]]. Exceeding `maxOutputSize` fails
    // with [[Core.Errors.UnsupportedFormatError]]. Existing bytes and count survive failure,
    // but growth can invalidate borrowed views even when the call fails.
    mtd decompressMember(output: *Array!{u8}, buffer: [..] const u8, maxOutputSize: u64 = Swag.U64.Max, maxHeaderSize: u64 = Swag.U64.Max)->GzipMember fail
        where .decoder.stream.stream keeps buffer
        where ends output
        where output apart from buffer, me
    {
        if overlapsStorage(output, buffer)
        {
            fail BadParameterError{}
        }

        return try .readMember(output, buffer, maxOutputSize, maxHeaderSize)
    }

    private mtd readMember!{Output}(output: *Output, buffer: [..] const u8, maxOutputSize, maxHeaderSize: u64)->GzipMember fail
        where .decoder.stream.stream keeps buffer
        where ends output
        where output apart from buffer, me
    {
        var member: GzipMember
        let headerSize = try readGzipHeader(buffer[until Math.min(buffer.count, maxHeaderSize)], ref member)
        let start      = output.count
        defer #fail output.truncate(start)
        try .decoder.decompressBlocks(output, buffer[headerSize to], Inflate.MaxDistance, maxOutputSize, computeAdler: false)

        // Inflate may have prefetched bytes of the trailer or the next member.
        .decoder.stream.discardToNextByte()
        .decoder.stream.revert()
        let trailer = headerSize + .decoder.stream.bytePosition()
        if trailer > buffer.count or buffer.count - trailer < 8
        {
            fail InvalidFormatError{"truncated gzip trailer"}
        }

        let decoded = output.toSlice()[start to]
        if Math.readLittleEndian!{u32}(buffer, trailer + 4) != cast #wrap (u32, decoded.count)
        {
            fail InvalidFormatError{"gzip size does not match the trailer"}
        }

        let crc = Math.readLittleEndian!{u32}(buffer, trailer)
        if crc != Hash.Crc32.compute(decoded)
        {
            fail InvalidFormatError{"gzip CRC-32 does not match the trailer"}
        }

        member.encodedSize      = trailer + 8
        member.compressedOffset = headerSize
        member.compressedSize   = trailer - headerSize
        member.crc32            = crc
        return member
    }
}

private func appendGzipTrailer(result: *Array!{u8}, buffer: [..] const u8)
{
    var trailer: [8] u8
    Math.writeLittleEndian!{u32}(trailer, 0, Hash.Crc32.compute(buffer))
    Math.writeLittleEndian!{u32}(trailer, 4, cast #wrap (u32, buffer.count))
    result.add(trailer)
}

private func readGzipHeader(buffer: [..] const u8, member: *GzipMember)->u64 fail
{
    const HeaderSize     = 10_u64
    const HeaderChecksum = 2_u8
    const ExtraField     = 4_u8
    const FileName       = 8_u8
    const Comment        = 16_u8
    const Reserved       = 0xE0_u8
    if buffer.count < HeaderSize or buffer[0] != 0x1F or buffer[1] != 0x8B or buffer[2] != 8
    {
        fail InvalidFormatError{"invalid gzip member header"}
    }

    let flags = buffer[3]
    if flags & Reserved
    {
        fail InvalidFormatError{"gzip header has reserved flags set"}
    }

    var offset = HeaderSize
    if flags & ExtraField
    {
        let size = try readGzipU16(buffer, ref offset, "truncated gzip extra field size")
        if size > buffer.count - offset
        {
            fail InvalidFormatError{"truncated gzip extra field"}
        }

        offset += size
    }

    // The optional filename and comment each end in a zero byte.
    for flag in [FileName, Comment] where flags & flag
    {
        let start = offset
        while offset < buffer.count and buffer[offset] != 0
        {
            offset += 1
        }

        if offset == buffer.count
        {
            fail InvalidFormatError{"unterminated gzip header field"}
        }

        if flag == FileName
        {
            member.nameOffset = start
            member.nameSize   = offset - start
        }

        offset += 1
    }

    if flags & HeaderChecksum
    {
        let expected = cast #wrap (u16, Hash.Crc32.compute(buffer[until offset]))
        if (try readGzipU16(buffer, ref offset, "truncated gzip header checksum")) != expected
        {
            fail InvalidFormatError{"gzip header checksum mismatch"}
        }
    }

    return offset
}

private func readGzipU16(buffer: [..] const u8, offset: *u64, truncated: string)->u16 fail
{
    if buffer.count - deref offset < 2
    {
        fail InvalidFormatError{truncated}
    }

    let value = Math.readLittleEndian!{u16}(buffer, deref offset)
    deref offset += 2
    return value
}
