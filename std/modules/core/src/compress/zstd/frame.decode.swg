#global #[Swag.StrictSafety]
#global namespace Compress.Zstd
#global internal

using Core.Errors

private const MinInitialDecodeReserve = 128_u64 * 1024 * 1024

func decodeFrames!{Output}(result: *Output, buffer: [..] const u8, limit: u64) fail
    where ends result
{
    if not buffer.count
    {
        fail InvalidFormatError{"missing Zstandard frame"}
    }

    var offset = 0_u64
    while offset < buffer.count
    {
        offset += try decodeNextFrame(result, buffer[offset to], limit)
    }
}

func decodeNextFrame!{Output}(result: *Output, frame: [..] const u8, limit: u64)->u64 fail
    where ends result
{
    if frame.count < 4
    {
        fail InvalidFormatError{"truncated Zstandard frame magic"}
    }

    let magic = Math.readLittleEndian!{u32}(frame, 0)
    if magic == Magic
    {
        #static if Output == Array!{u8}
        {
            return try decodeOwnedFrame(result, frame, limit)
        }
        else
        {
            return try decodeFixedFrame(result, frame, limit)
        }
    }

    if (magic & 0xFFFFFFF0) != 0x184D2A50
    {
        fail InvalidFormatError{"invalid Zstandard frame magic"}
    }

    if frame.count < 8
    {
        fail InvalidFormatError{"truncated Zstandard skippable frame header"}
    }

    let size = cast(u64, Math.readLittleEndian!{u32}(frame, 4))
    if size > frame.count - 8
    {
        fail InvalidFormatError{"truncated Zstandard skippable frame"}
    }

    return 8 + size
}

private func decodeOwnedFrame(result: *Array!{u8}, frame: [..] const u8, limit: u64)->u64 fail
    where ends result
{
    var literals: LiteralDecoder
    return try decodeFrame(result, frame, limit, ref literals)
}

func decodeFixedFrame(result: *FixedOutput, frame: [..] const u8, limit: u64)->u64 fail
    where ends result
{
    var literals: LiteralDecoder
    return try decodeFrame(result, frame, limit, ref literals)
}

// The wrappers own literal scratch for one frame, apart from the decoder's output.
private func decodeFrame!{Output}(result: *Output, frame: [..] const u8, limit: u64, literals: *LiteralDecoder)->u64 fail
    where ends result
    where ends literals
    where literals apart from result
{
    let header = try readHeader(frame)
    let start  = result.count
    if header.known and header.size > limit - start
    {
        fail UnsupportedFormatError{"Zstandard output exceeds the configured limit"}
    }

    // Keep eager allocation bounded while avoiding repeated growth for small multi-block frames.
    #static if Output == Array!{u8}
    {
        if header.known and header.size > MaxBlock and header.size <= Hardware.memoryShare(MinInitialDecodeReserve)
        {
            result.reserve(start + header.size)
        }
    }

    let maxBlock = Math.min(MaxBlock, header.window)
    var cursor   = header.consumed
    var sequences: SequenceDecoder
    for
    {
        let info  = try readBlockHeader(frame, cursor, maxBlock)
        let block = frame[cursor + 3 until info.end]
        cursor = info.end

        let decoded   = result.count - start
        let permitted = Math.min(maxBlock, header.size - decoded)
        let available = limit - result.count
        if info.kind == 2
        {
            let section  = try literals.decode(block, maxBlock)
            let capacity = Math.min(available, permitted)
            let history  = Math.min(decoded, header.window)
            let written  = result.count
            #[Swag.Trusted("The decoder writes these bytes in their order, and 'truncate' cuts the rest")]
            {
                discard result.emplaceSlice(capacity)
            }

            let destination = result.toSlice()[written - history until]
            result.truncate(written + try sequences.decode(destination, history, header.window, section.literals, block[section.consumed to], available < permitted))
        }
        else
        {
            if info.size > permitted
            {
                fail InvalidFormatError{"Zstandard block exceeds the declared decoded size"}
            }

            if info.size > available
            {
                fail UnsupportedFormatError{"Zstandard output exceeds the configured limit"}
            }

            if info.kind == 0
            {
                result.add(block)
            }
            else if info.size
            {
                #[Swag.Trusted("The call writes all the new bytes")]
                {
                    Slice.fill(result.emplaceSlice(info.size), block[0])
                }
            }
        }

        if info.last
        {
            break
        }
    }

    if header.known and result.count - start != header.size
    {
        fail InvalidFormatError{"Zstandard frame decoded size mismatch"}
    }

    if header.checksum
    {
        if frame.count - cursor < 4
        {
            fail InvalidFormatError{"truncated Zstandard frame checksum"}
        }

        if Math.readLittleEndian!{u32}(frame, cursor) != contentChecksum(result.toSlice()[start to])
        {
            fail InvalidFormatError{"Zstandard frame checksum mismatch"}
        }

        cursor += 4
    }

    return cursor
}
