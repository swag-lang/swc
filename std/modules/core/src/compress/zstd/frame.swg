#global namespace Compress.Zstd

using Core.Errors

private const MinParallelBytes        = 1024_u64 * 1024
private const MaxBufferedBytes        = 16 * MinParallelBytes
private const MaxInitialDecodeReserve = 128_u64 * 1024 * 1024

private struct FrameRange
{
    packedStart: u64
    packedEnd:   u64
    outputStart: u64
    size:        u64
    decoded:     u64
}

// Decompresses the Zstandard frames in `buffer` into an owned array (RFC 8878).
//
// Accepts concatenated and skippable frames and verifies any advertised sizes and checksums.
// `maxOutputSize` limits total decoded bytes. Malformed frames fail with
// [[Core.Errors.InvalidFormatError]]. Output beyond the limit or a required dictionary
// fails with [[Core.Errors.UnsupportedFormatError]].
// Large groups of independent frames can decode concurrently in bounded batches.
public func decompress(buffer: [..] const u8, maxOutputSize: u64)->Array!{u8} fail
{
    var result: #returntype
    try decode(ref result, buffer, maxOutputSize)
    return result
}

// Decompresses the Zstandard frames in `buffer` into `output` and returns the bytes written.
//
// Overlapping slices fail with [[Core.Errors.BadParameterError]]. Insufficient capacity
// fails with [[Core.Errors.UnsupportedFormatError]]. The call can modify `output` before failing.
// Successful calls preserve unused bytes in `output`. For concurrent decoding of frames
// without a declared size, this function can use a temporary buffer of up to 16 MiB.
public func decompressInto(output: [..] u8, buffer: [..] const u8)->u64 fail
{
    if lzBuffersOverlap(output, buffer)
    {
        fail BadParameterError{}
    }

    var result = FixedOutput{bytes: output}
    try decode(ref result, buffer, output.count)
    return result.count
}

private func decode!{Output}(result: *Output, buffer: [..] const u8, limit: u64) fail
    where ends result
{
    let allocator = Memory.workerAllocator()
    if limit >= MinParallelBytes and buffer.count and Swag.workerCount() > 1 and allocator
    {
        try decodeParallelFrames(result, buffer, limit, allocator)
    }
    else
    {
        try decodeFrames(result, buffer, limit)
    }
}

private func decodeFrames!{Output}(result: *Output, buffer: [..] const u8, limit: u64) fail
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

private func decodeNextFrame!{Output}(result: *Output, frame: [..] const u8, limit: u64)->u64 fail
    where ends result
{
    if frame.count < 4
    {
        fail InvalidFormatError{"truncated Zstandard frame magic"}
    }

    let magic = Math.readLittleEndian!{u32}(frame, 0)
    if magic == Magic
    {
        return try decodeFrame(result, frame, limit)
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

private func decodeFrame!{Output}(result: *Output, frame: [..] const u8, limit: u64)->u64 fail
    where ends result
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
        if header.known and header.size > MaxBlock and header.size <= MaxInitialDecodeReserve
        {
            result.reserve(start + header.size)
        }
    }

    let maxBlock = Math.min(MaxBlock, header.window)
    var cursor   = header.consumed
    var literals:  LiteralDecoder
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

private func decodeParallelFrames!{Output}(result: *Output, buffer: [..] const u8, limit: u64, allocator: Swag.IAllocator) fail
    where ends result
{
    const Owned         = Output == Array!{u8}
    const BatchSize     = 16_u64
    const MaxKnownBytes = Owned ? MaxBufferedBytes : Swag.U64.Max
    var workspace: Array!{u8}
    var offset = 0_u64
    while offset < buffer.count
    {
        var ranges: [BatchSize] FrameRange
        let start    = offset
        let capacity = limit - result.count
        let known    = Math.min(capacity, MaxKnownBytes)
        let bounded  = Math.min(capacity, MaxBufferedBytes)
        var inexact  = false
        var count    = 0_u64
        var planned  = 0_u64
        while count < BatchSize and offset < buffer.count
        {
            let frame = buffer[offset to]
            if frame.count < 4 or Math.readLittleEndian!{u32}(frame, 0) != Magic
            {
                break
            }

            let header = try readHeader(frame)
            let cap    = inexact or not header.known ? bounded : known
            if planned > cap
            {
                break
            }

            let scan = try scanFrame!{not Owned}(frame, header, cap - planned)
            if not scan.consumed
            {
                break
            }

            let next = offset + scan.consumed
            ranges[count] = {packedStart: offset, packedEnd: next, outputStart: planned, size: scan.size}
            count         += 1
            offset        = next
            planned       += scan.size
            inexact       = inexact or scan.inexact
        }

        if count < 2 or planned < MinParallelBytes
        {
            if count
            {
                try decodeFrames(result, buffer[start until offset], limit)
            }
            else
            {
                offset += try decodeNextFrame(result, buffer[offset to], limit)
            }

            continue
        }

        // Unknown sizes use disjoint upper-bound slots. A caller buffer stages these
        // slots separately so that compaction writes only the bytes actually decoded.
        let staged = not Owned and inexact
        let first  = result.count
        #[Swag.Trusted("Each frame writes its part, and only what it wrote is kept")]
        {
            if staged
            {
                workspace.clear()
                discard workspace.emplaceSlice(planned)
            }
            else
            {
                discard result.emplaceSlice(planned)
            }
        }

        let destination = staged ? workspace.toSlice() : result.toSlice()[first until]
        try parallel for |ref ranges, destination, buffer, allocator| index in count
        {
            Memory.withAllocator(allocator)
            {
                let range   = ranges[index]
                var segment = FixedOutput{bytes: destination[range.outputStart until range.outputStart + range.size]}
                discard try decodeFrame(ref segment, buffer[range.packedStart until range.packedEnd], range.size)
                ranges[index].decoded = segment.count
            }
        }

        if not inexact
        {
            continue
        }

        if staged
        {
            for range in ranges[until count]
            {
                result.add(destination[range.outputStart until range.outputStart + range.decoded])
            }

            continue
        }

        // Short frames leave gaps. Close them in order so that later parts remain readable.
        var kept = 0_u64
        for range in ranges[until count]
        {
            if kept != range.outputStart
            {
                Slice.copyOverlapping(destination[kept until kept + range.decoded], destination[range.outputStart until range.outputStart + range.decoded])
            }

            kept += range.decoded
        }

        result.truncate(first + kept)
    }
}
