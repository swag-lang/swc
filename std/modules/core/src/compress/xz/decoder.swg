#global namespace Compress.Xz
#global #[Swag.StrictSafety]

using Core.Errors

private const Magic:       [6] u8 = [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]
private const FooterMagic: [2] u8 = [0x59, 0x5A]
private const Lzma2Filter         = 0x21_u64
private const HeaderSize          = 12_u64
private const FooterSize          = 12_u64

// A size that a block header leaves out. A number of the format holds at most 63 bits.
private const UnknownSize = Swag.U64.Max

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
        matches = Math.readLittleEndian!{u32}(stored, 0) == Hash.Crc32.compute(plain)

    case 4:
        matches = Math.readLittleEndian!{u64}(stored, 0) == Hash.Crc64.compute(plain, .IsoXz)

    case 10:
        var sha: Hash.Sha256
        sha.update(plain)
        let digest = sha.finalize()
        for word, index in digest where Math.readBigEndian!{u32}(stored, index * 4) != word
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

// Fails unless `stored` starts with the CRC-32 of `data`, as every structure outside the blocks does.
private func verifyStructure(data, stored: [..] const u8) fail
{
    if Math.readLittleEndian!{u32}(stored, 0) != Hash.Crc32.compute(data)
    {
        fail InvalidFormatError{"xz structure checksum does not match"}
    }
}

// Fails unless `padding` holds only zeros.
private func verifyPadding(padding: [..] const u8) fail
{
    for byte in padding where byte != 0
    {
        fail InvalidFormatError{"xz padding is not zero"}
    }
}

// One filter of a block, with its properties inside the block header.
private struct Filter
{
    id:         u64
    properties: [..] const u8
}

// What the header of a block states.
private struct BlockHeader
{
    packedSize = UnknownSize     // Size of the LZMA2 data.
    plainSize  = UnknownSize     // Size of the decoded block.
    filters: Array!{Filter}      // The filters in front of LZMA2.
}

// The sizes of a decoded block, which the index of its stream repeats.
private struct BlockSizes
{
    unpadded: u64     // Header, LZMA2 data and check, without the padding.
    plain:    u64     // Decoded bytes.
}

// Reads a block header without its CRC-32. The last filter must be LZMA2, which is left out.
private func readBlockHeader(header: [..] const u8)->BlockHeader fail
{
    let flags = cast(u32, header[1])
    if flags & 0x3C
    {
        fail UnsupportedFormatError{"xz block uses unknown options"}
    }

    var result: #returntype
    var cursor = 2_u64
    if flags & 0x40
    {
        result.packedSize = try readVarint(header, ref cursor)
    }

    if flags & 0x80
    {
        result.plainSize = try readVarint(header, ref cursor)
    }

    let filters = ref result.filters
    for _ in (flags & 3) + 1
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

    try verifyPadding(header[cursor to])
    return result
}

// Returns the bytes that pad `size` to a multiple of four.
private func paddingOf(size: u64)->u64 => (4 - size % 4) % 4

// Decodes the block at the start of `buffer` into `result`, and returns its sizes.
private func decodeBlock(buffer: [..] const u8, check: u32, maxOutputSize: u64, result: *Array!{u8})->BlockSizes fail
{
    let headerSize = (cast(u64, buffer[0]) + 1) * 4
    if headerSize > buffer.count
    {
        fail InvalidFormatError{"xz block header is cut"}
    }

    // The header ends with its own CRC-32.
    let checkedSize = headerSize - 4
    try verifyStructure(buffer[until checkedSize], buffer[checkedSize until headerSize])

    let header     = try readBlockHeader(buffer[until checkedSize])
    let room       = maxOutputSize - Math.min(maxOutputSize, result.count)
    var block: Array!{u8}
    let packedSize = try Lzma.decodeLzma2(buffer[headerSize until], room, ref block)
    if (header.packedSize != UnknownSize and header.packedSize != packedSize) or
       (header.plainSize != UnknownSize and header.plainSize != block.count)
    {
        fail InvalidFormatError{"xz block does not have the size that its header states"}
    }

    for filter in header.filters.reversed()
    {
        try applyFilter(filter.id, filter.properties, block.toSlice())
    }

    let packedEnd = headerSize + packedSize
    let at        = packedEnd + paddingOf(packedEnd)
    let size      = checkSize(check)
    if at + size > buffer.count
    {
        fail InvalidFormatError{"xz block check is cut"}
    }

    try verifyPadding(buffer[packedEnd until at])
    try verifyCheck(check, buffer[at until at + size], block.toSlice())
    result.add(block.toSlice())
    return {unpadded: packedEnd + size, plain: block.count}
}

// Reads the index at the start of `buffer`, which must list `blocks`, and returns the bytes it spans.
private func readIndex(buffer: [..] const u8, blocks: [..] const BlockSizes)->u64 fail
{
    var at = 1_u64
    if try readVarint(buffer, ref at) != blocks.count
    {
        fail InvalidFormatError{"xz index does not list the blocks of its stream"}
    }

    for ref block in blocks
    {
        if try readVarint(buffer, ref at) != block.unpadded or try readVarint(buffer, ref at) != block.plain
        {
            fail InvalidFormatError{"xz index does not list the blocks of its stream"}
        }
    }

    let padded = at + paddingOf(at)
    if padded + 4 > buffer.count
    {
        fail InvalidFormatError{"xz index is cut"}
    }

    try verifyPadding(buffer[at until padded])
    try verifyStructure(buffer[until padded], buffer[padded until padded + 4])
    return padded + 4
}

// Checks the footer at the start of `buffer`: it repeats the size of the index and the stream flags.
private func readFooter(buffer: [..] const u8, indexSize: u64, flags: [..] const u8) fail
{
    if buffer.count < FooterSize
    {
        fail InvalidFormatError{"xz stream ends before its footer"}
    }

    try verifyStructure(buffer[4 until 10], buffer[until 4])
    if (cast(u64, Math.readLittleEndian!{u32}(buffer, 4)) + 1) * 4 != indexSize or
       not Slice.equals(buffer[8 until 10], flags) or
       not Slice.equals(buffer[10 until 12], FooterMagic)
    {
        fail InvalidFormatError{"xz footer does not match its stream"}
    }
}

// Decompresses the xz streams in `buffer` into an owned array.
//
// A block may chain the delta and branch filters (x86, PowerPC, ARM, ARM Thumb, SPARC, ARM64) in
// front of LZMA2. CRC-32, CRC-64 and SHA-256 integrity checks are verified; other check types are
// skipped. The headers, the index and the footer of each stream are always checked.
// Concatenated streams, with the zero padding between them, decode as one. Bytes after the last
// stream are ignored. A malformed stream fails with [[Core.Errors.InvalidFormatError]], another
// filter or an unknown option with [[Core.Errors.UnsupportedFormatError]], and output beyond `maxOutputSize` with
// [[Core.Errors.OverflowError]].
public func decompress(buffer: [..] const u8, maxOutputSize: u64)->Array!{u8} fail
{
    var result: #returntype
    var blocks: Array!{BlockSizes}
    var at      = 0_u64
    var streams = 0_u32
    while at < buffer.count
    {
        // Streams may be separated by zero padding in multiples of four bytes.
        if streams
        {
            while at + 4 <= buffer.count and not Math.readLittleEndian!{u32}(buffer, at)
            {
                at += 4
            }
        }

        if at + HeaderSize > buffer.count or not Slice.equals(buffer[at until at + 6], Magic)
        {
            break
        }

        let flags = buffer[at + 6 until at + 8]
        try verifyStructure(flags, buffer[at + 8 until at + HeaderSize])
        if flags[0] or flags[1] & 0xF0
        {
            fail UnsupportedFormatError{"xz stream uses unknown options"}
        }

        streams += 1
        at      += HeaderSize
        blocks.clear()
        while at < buffer.count and buffer[at]
        {
            let block = try decodeBlock(buffer[at until], flags[1], maxOutputSize, ref result)
            blocks.add(block)

            // The check is a multiple of four bytes, so padding the whole block pads its data.
            at += block.unpadded + paddingOf(block.unpadded)
        }

        if at >= buffer.count
        {
            fail InvalidFormatError{"xz stream ends before its index"}
        }

        let indexSize = try readIndex(buffer[at until], blocks.toSlice())
        at += indexSize
        try readFooter(buffer[at until], indexSize, flags)
        at += FooterSize
    }

    if not streams
    {
        fail InvalidFormatError{"data is not an xz stream"}
    }

    return result
}
