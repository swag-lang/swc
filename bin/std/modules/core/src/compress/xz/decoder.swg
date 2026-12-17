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

// Decompresses the xz streams in `buffer` into an owned array.
//
// Each block must use the LZMA2 filter alone, which is what `xz` writes unless a branch filter is
// requested. The integrity checks are skipped, not verified; the LZMA2 framing is still checked.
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
            if filters != 1
            {
                fail UnsupportedFormatError{"xz branch and delta filters are not supported"}
            }

            let filter = try readVarint(header, ref cursor)
            if filter != Lzma2Filter
            {
                fail UnsupportedFormatError{"xz filter is not supported"}
            }

            at += headerSize
            let used = try Lzma.decodeLzma2(buffer[at to], maxOutputSize, ref result)
            at += used
            at += (4 - (at - blockStart) % 4) % 4
            at += checkSize(check)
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
