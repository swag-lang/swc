#global namespace Compress.Xz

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

// Verifies the CRC-32, CRC-64 or SHA-256 integrity check that follows a block.
private func verifyCheck(kind: u32, stored: [..] const u8, plain: [..] const u8) fail
{
    var matches = true
    switch kind
    {
    case 1:
        let value = Hash.Crc32.compute(plain)
        matches = stored.count == 4 and
                  stored[0] == cast(u8, value & 0xFF) and
                  stored[1] == cast(u8, (value >> 8) & 0xFF) and
                  stored[2] == cast(u8, (value >> 16) & 0xFF) and
                  stored[3] == cast(u8, value >> 24)

    case 4:
        let value = Hash.Crc64.compute(plain, .IsoXz)
        for index in 8
        {
            if stored.count != 8 or stored[index] != cast(u8, (value >> (index * 8)) & 0xFF)
            {
                matches = false
            }
        }

    case 10:
        var sha: Hash.Sha256
        sha.update(plain)
        let digest = sha.finalize()
        for word, index in digest
        {
            if stored.count != 32
            {
                matches = false
                break
            }

            let packed = cast(u32, stored[index * 4]) << 24 |
                         cast(u32, stored[index * 4 + 1]) << 16 |
                         cast(u32, stored[index * 4 + 2]) << 8 |
                         cast(u32, stored[index * 4 + 3])
            if packed != word
            {
                matches = false
            }
        }

    default:
        break
    }

    if not matches
    {
        fail InvalidFormatError{"xz integrity check does not match"}
    }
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
    var result: #returntype
    var at      = 0_u64
    var streams = 0_u32
    while at < buffer.count
    {
        // Streams may be separated by zero padding in multiples of four bytes.
        if streams > 0
        {
            while at + 4 <= buffer.count and
                  buffer[at] == 0 and
                  buffer[at + 1] == 0 and
                  buffer[at + 2] == 0 and
                  buffer[at + 3] == 0
            {
                at += 4
            }

            if at >= buffer.count
            {
                break
            }
        }

        if at + 12 > buffer.count or not Slice.equals(buffer[at until at + 6], Magic)
        {
            if streams == 0
            {
                fail InvalidFormatError{"data is not an xz stream"}
            }

            break
        }

        streams += 1
        let check = cast(u32, buffer[at + 7]) & 0x0F
        at += 12
        while true
        {
            if at >= buffer.count
            {
                fail InvalidFormatError{"xz stream ends before its index"}
            }

            if buffer[at] == 0
            {
                break
            }

            let blockStart = at
            let headerSize = (cast(u64, buffer[at]) + 1) * 4
            if at + headerSize > buffer.count
            {
                fail InvalidFormatError{"xz block header is cut"}
            }

            let header = buffer[at until at + headerSize - 4]
            let flags  = cast(u32, header[1])
            var cursor = 2_u64
            if (flags & 0x40) != 0
            {
                discard try readVarint(header, ref cursor)
            }

            if (flags & 0x80) != 0
            {
                discard try readVarint(header, ref cursor)
            }

            let filters = (flags & 3) + 1
            var ids:        Array!{u64}
            var properties: Array!{[..] const u8}
            for filters
            {
                ids.add(try readVarint(header, ref cursor))
                let size = try readVarint(header, ref cursor)
                if size > header.count - cursor
                {
                    fail InvalidFormatError{"xz filter properties are cut"}
                }

                properties.add(header[cursor until cursor + size])
                cursor += size
            }

            if ids[ids.count - 1] != Lzma2Filter
            {
                fail UnsupportedFormatError{"xz filter is not supported"}
            }

            at += headerSize
            var block: Array!{u8}
            let used = try Lzma.decodeLzma2(buffer[at to], maxOutputSize - Math.min(maxOutputSize, result.count), ref block)
            for index in ids.count - 1
            {
                let last = ids.count - 2 - index
                try applyFilter(ids[last], properties[last], block.toSlice())
            }

            at += used
            at += (4 - (at - blockStart) % 4) % 4
            let size = checkSize(check)
            if at + size > buffer.count
            {
                fail InvalidFormatError{"xz block check is cut"}
            }

            try verifyCheck(check, buffer[at until at + size], block.toSlice())
            result.add(block.toSlice())
            at += size
        }

        // The index lists the blocks; the blocks have been read, so it is only skipped.
        at += 1
        let records = try readVarint(buffer, ref at)
        for records * 2
        {
            discard try readVarint(buffer, ref at)
        }

        at += (4 - (at % 4)) % 4
        at += 4 + 12
    }

    if streams == 0
    {
        fail InvalidFormatError{"data is not an xz stream"}
    }

    return result
}
