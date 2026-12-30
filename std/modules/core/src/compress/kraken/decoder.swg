#global internal
#global namespace Compress.Kraken
#global #[Swag.StrictSafety]

using Core.Errors

// Format reference for the independent Kraken framing and entropy layouts:
// https://github.com/lvlvllvlvllvlvl/oozextract/tree/f78768845bde41a7c528815e57660d5c5ceec369
// (oozextract 0.5.8, MIT). This reader uses checked slices and a scalar bit cursor.

// Decodes one independent Kraken block of up to 256 KiB into its exact output span.
//
// The input includes the two-byte block header. The caller supplies disjoint input
// and output buffers. Overlap fails with [[Core.Errors.BadParameterError]].
// Supports stored blocks, fills, Huffman and run-length streams,
// and both literal modes of Kraken. Unsupported coding modes and invalid lengths fail.
// Discard the destination on failure, as a prefix may have been written.
public func decompressInto(output: [..] u8, buffer: [..] const u8) fail
{
    if lzBuffersOverlap(output, buffer)
    {
        fail BadParameterError{}
    }

    var source = Reader{bytes: buffer}
    let header = try source.big(2)
    if header != 0x8C06 and header != 0xCC06
    {
        fail UnsupportedFormatError{"unsupported Kraken block header"}
    }

    if output.count == 0 or output.count > 262144
    {
        fail InvalidFormatError{"invalid Kraken block size"}
    }

    if header == 0xCC06
    {
        try copyExact(output, buffer[2 to])
        return
    }

    let quantum = try source.big(3)
    if quantum == 0x7FFFF and buffer.count == 6
    {
        for ref value in output
        {
            deref value = buffer[5]
        }

        return
    }

    if (quantum & 0x3FFFF) + 1 != buffer.count - 5
    {
        fail InvalidFormatError{"invalid Kraken quantum size"}
    }

    var at = 0_u64
    while at < output.count
    {
        let size = Math.min(131072_u64, output.count - at)
        if not ((try source.peek()) & 128)
        {
            let plain = try source.entropy(size)
            try copyExact(output[at until at + size], plain.toSlice())
        }
        else
        {
            let tag  = try source.big(3)
            let mode = (tag >> 19) & 15
            let data = try source.take(tag & 0x7FFFF)
            if data.count == size and mode == 0
            {
                try copyExact(output[at until at + size], data)
            }
            else if data.count < size and mode <= 1
            {
                var chunk = Reader{bytes: data}
                try chunk.expand(output[until at + size], at, mode == 0)
            }
            else
            {
                fail UnsupportedFormatError{"unsupported Kraken chunk"}
            }
        }

        at += size
    }

    if source.at != buffer.count
    {
        fail InvalidFormatError{"trailing Kraken block data"}
    }
}

func copyExact(target: [..] u8, data: [..] const u8) fail
{
    if target.count != data.count
    {
        fail InvalidFormatError{"unexpected Kraken stream length"}
    }

    if data.count
    {
        Slice.copy(target, data)
    }
}

struct Reader
{
    bytes: [..] const u8
    at:    u64
}

impl Reader
{
    mtd const peek()->u8 fail
    {
        if .at >= .bytes.count
        {
            fail InvalidFormatError{"truncated Kraken stream"}
        }

        return .bytes[.at]
    }

    mtd take(n: u64)->[..] const u8 fail
    {
        if n > .bytes.count - .at
        {
            fail InvalidFormatError{"truncated Kraken stream"}
        }

        .at += n
        return .bytes[.at - n until .at]
    }

    mtd big(n: u64)->u64 fail
    {
        var result = 0_u64
        for byte in try .take(n)
        {
            result = (result << 8) | byte
        }

        return result
    }
}
