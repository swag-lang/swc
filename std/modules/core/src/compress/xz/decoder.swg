#global namespace Compress.Xz
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core.Errors

private const Magic: [6] u8 = [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]
private const Lzma2Filter   = 0x21_u64

// Reads a variable-length integer of up to nine bytes, seven bits at a time.
private func readVarint(buffer: [..] const u8, at: *u64)->u64 fail
{
    var value = 0_u64
    for index in 9
    {
        if deref at >= buffer.count
        {
            fail InvalidFormatError{"xz data ends inside a number"}
        }

        let byte = cast(u64, buffer[deref at])
        deref at += 1
        value    |= (byte & 0x7F) << (index * 7)
        if (byte & 0x80) == 0
        {
            return value
        }
    }

    fail InvalidFormatError{"xz number is too long"}
}

// Returns the size of the integrity check a stream declares in its flags.
private func checkSize(kind: u32)->u64
{
    if kind == 0
    {
        return 0
    }

    return 4_u64 << ((kind - 1) / 3)
}

// Undoes one non-compressing filter of a block, in place.
private func applyFilter(id: u64, properties: [..] const u8, data: [..] u8) fail
{
    if properties.count and id != 3
    {
        fail UnsupportedFormatError{"xz branch filter start offsets are not supported"}
    }

    switch id
    {
    case 3:
        if properties.count != 1
        {
            fail InvalidFormatError{"xz delta filter properties are invalid"}
        }

        Filters.delta(data, cast(u64, properties[0]) + 1)

    case 4:
        Filters.x86(data)

    case 5:
        Filters.powerPc(data)

    case 7:
        Filters.arm(data)

    case 8:
        Filters.armThumb(data)

    case 9:
        Filters.sparc(data)

    case 10:
        Filters.arm64(data)

    default:
        fail UnsupportedFormatError{"xz filter is not supported"}
    }
}

// Verifies the CRC-32, CRC-64 or SHA-256 integrity check that follows a block. `stored` holds the
// size that [[checkSize]] gives for `kind`.
private func verifyCheck(kind: u32, stored: [..] const u8, plain: [..] const u8) fail
{
    var matches = true
    switch kind
    {
    case 1:
        matches = Math.readLittleEndian!{u32}(stored.buffer) == Hash.Crc32.compute(plain)

    case 4:
        matches = Math.readLittleEndian!{u64}(stored.buffer) == Hash.Crc64.compute(plain, .IsoXz)

    case 10:
        var sha: Hash.Sha256
        sha.update(plain)
        let digest = sha.finalize()
        for word, index in digest where Math.readBigEndian!{u32}(stored.buffer + index * 4) != word
        {
            matches = false
        }

    default:
        break
    }

    if not matches
    {
        fail InvalidFormatError{"xz integrity check does not match"}
    }
}

// One filter of a block, with its properties inside the block header.
private struct Filter
{
    id:         u64
    properties: [..] const u8
}

// Reads the filter chain of a block header. The last one must be LZMA2, which is left out.
private func readFilters(header: [..] const u8)->Array!{Filter} fail
{
    // The header may state the packed and the plain size of the block.
    let flags  = cast(u32, header[1])
    var cursor = 2_u64
    if flags & 0x40
    {
        discard try readVarint(header, ref cursor)
    }

    if flags & 0x80
    {
        discard try readVarint(header, ref cursor)
    }

    var filters: #returntype
    for (flags & 3) + 1
    {
        let id   = try readVarint(header, ref cursor)
        let size = try readVarint(header, ref cursor)
        if size > header.count - cursor
        {
            fail InvalidFormatError{"xz filter properties are cut"}
        }

        filters.add({id: id, properties: header[cursor until cursor + size]})
        cursor += size
    }

    if filters.popBack().id != Lzma2Filter
    {
        fail UnsupportedFormatError{"xz filter is not supported"}
    }

    return filters
}

// Returns the bytes that pad `size` to a multiple of four.
private func paddingOf(size: u64)->u64 => (4 - size % 4) % 4

// Decodes the block at the start of `buffer` into `result`, and returns the bytes it spans.
private func decodeBlock(buffer: [..] const u8, check: u32, maxOutputSize: u64, result: *Array!{u8})->u64 fail
{
    let headerSize = (cast(u64, buffer[0]) + 1) * 4
    if headerSize > buffer.count
    {
        fail InvalidFormatError{"xz block header is cut"}
    }

    // The header ends with its own CRC-32.
    let filters = try readFilters(buffer[until headerSize - 4])
    let room    = maxOutputSize - Math.min(maxOutputSize, result.count)
    var block: Array!{u8}
    var at      = headerSize + try Lzma.decodeLzma2(buffer[headerSize to], room, ref block)
    for index in filters.count
    {
        let filter = filters[filters.count - 1 - index]
        try applyFilter(filter.id, filter.properties, block.toSlice())
    }

    at += paddingOf(at)
    let size = checkSize(check)
    if at + size > buffer.count
    {
        fail InvalidFormatError{"xz block check is cut"}
    }

    try verifyCheck(check, buffer[at until at + size], block.toSlice())
    result.add(block.toSlice())
    return at + size
}

// Decompresses the xz streams in `buffer` into an owned array.
//
// A block may chain the delta and branch filters (x86, PowerPC, ARM, ARM Thumb, SPARC, ARM64) in
// front of LZMA2. CRC-32, CRC-64 and SHA-256 integrity checks are verified; other check types are
// skipped. The LZMA2 framing is always checked.
// Concatenated streams, with the zero padding between them, decode as one. A malformed stream
// fails with [[Core.Errors.InvalidFormatError]], another filter with
// [[Core.Errors.UnsupportedFormatError]], and output beyond `maxOutputSize` with
// [[Core.Errors.OverflowError]].
public func decompress(buffer: [..] const u8, maxOutputSize: u64)->Array!{u8} fail
{
    const HeaderSize = 12_u64
    const FooterSize = 12_u64
    var result: #returntype
    var at      = 0_u64
    var streams = 0_u32
    while at < buffer.count
    {
        // Streams may be separated by zero padding in multiples of four bytes.
        if streams
        {
            while at + 4 <= buffer.count and not Math.readLittleEndian!{u32}(buffer.buffer + at)
            {
                at += 4
            }
        }

        if at + HeaderSize > buffer.count or not Slice.equals(buffer[at until at + 6], Magic)
        {
            break
        }

        let check = cast(u32, buffer[at + 7]) & 0x0F
        streams += 1
        at      += HeaderSize
        while at < buffer.count and buffer[at]
        {
            at += try decodeBlock(buffer[at to], check, maxOutputSize, ref result)
        }

        if at >= buffer.count
        {
            fail InvalidFormatError{"xz stream ends before its index"}
        }

        // The index lists the blocks, which have been read. It is only skipped, with its CRC-32.
        at += 1
        let records = try readVarint(buffer, ref at)
        for records * 2
        {
            discard try readVarint(buffer, ref at)
        }

        at += paddingOf(at) + 4 + FooterSize
    }

    if not streams
    {
        fail InvalidFormatError{"data is not an xz stream"}
    }

    return result
}
