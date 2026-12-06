#global namespace Compress.Zstd

using Core.Errors

internal const Magic                  = 0xFD2FB528_u32
internal const MaxBlock               = 128_u64 * 1024
private const MinParallelBytes        = 1024_u64 * 1024
private const MaxBufferedBytes        = 16 * MinParallelBytes
private const MaxInitialDecodeReserve = 128_u64 * 1024 * 1024

private struct FrameHeader
{
    consumed: u64
    window:   u64
    size:     u64
    known:    bool
    checksum: bool
}

private struct BlockHeader
{
    kind: u32
    size: u64
    end:  u64
    last: bool
}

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
    try decode!{true}(ref result, buffer, maxOutputSize)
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

    var result = Array!{u8}{buffer: output.buffer, capacity: output.count}
    defer result.buffer = null
    try decode!{false}(ref result, buffer, output.count)
    return result.count
}

private func decode!{Owned: bool}(result: *Array!{u8}, buffer: [..] const u8, limit: u64) fail
{
    let allocator = Swag.getContext().allocator
    let allocatorType: typeinfo = Swag.Allocator
    if limit >= MinParallelBytes and
       buffer.count and
       Swag.workerCount() > 1 and
       allocator and
       Swag.kindOf(allocator) == allocatorType
    {
        try decodeParallelFrames!{Owned}(result, buffer, limit, allocator)
    }
    else
    {
        try decodeFrames(result, buffer, limit)
    }
}

private func readHeader(frame: [..] const u8)->FrameHeader fail
{
    if frame.count < 5
    {
        fail InvalidFormatError{"truncated Zstandard frame header"}
    }

    let flags = frame[4]
    if flags & 8
    {
        fail InvalidFormatError{"Zstandard frame header has a reserved bit set"}
    }

    let single          = (flags & 32) != 0
    let sizeFlag        = flags >> 6
    let sizeWidth       = sizeFlag ? 1_u32 << sizeFlag : (single ? 1_u32 : 0)
    let dictionaryFlag  = flags & 3
    let dictionaryWidth = dictionaryFlag == 3 ? 4_u32 : cast(u32, dictionaryFlag)
    let headerSize      = 5_u64 + (single ? 0 : 1) + dictionaryWidth + sizeWidth
    if headerSize > frame.count
    {
        fail InvalidFormatError{"truncated Zstandard frame header fields"}
    }

    var cursor = 5_u64
    var window = 0_u64
    if not single
    {
        let windowByte = frame[cursor]
        cursor += 1
        let base = 1_u64 << (10 + (windowByte >> 3))
        window = base + ((base >> 3) * (windowByte & 7))
    }

    if dictionaryWidth and readLittle(frame.buffer + cursor, dictionaryWidth)
    {
        fail UnsupportedFormatError{"Zstandard frame requires an external dictionary"}
    }

    cursor += dictionaryWidth
    var size = Swag.U64.Max
    if sizeWidth
    {
        size = readLittle(frame.buffer + cursor, sizeWidth)
        if sizeWidth == 2
        {
            size += 256
        }
    }

    if single
    {
        window = size
    }

    return {consumed: headerSize, window: window, size: size, known: sizeWidth != 0, checksum: (flags & 4) != 0}
}

#[Swag.Inline]
private func readBlockHeader(frame: [..] const u8, cursor, maxBlock: u64)->BlockHeader fail
{
    if frame.count - cursor < 3
    {
        fail InvalidFormatError{"truncated Zstandard block header"}
    }

    let field  = cast(u32, readLittle(frame.buffer + cursor, 3))
    let kind   = (field >> 1) & 3
    let size   = cast(u64, field >> 3)
    let stored = kind == 1 ? 1_u64 : size
    if kind == 3 or size > maxBlock or stored > frame.count - cursor - 3
    {
        fail InvalidFormatError{"invalid Zstandard block type or size"}
    }

    return {kind: kind, size: size, end: cursor + 3 + stored, last: (field & 1) != 0}
}

private func decodeFrames(result: *Array!{u8}, buffer: [..] const u8, limit: u64) fail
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

private func decodeNextFrame(result: *Array!{u8}, frame: [..] const u8, limit: u64)->u64 fail
{
    if frame.count < 4
    {
        fail InvalidFormatError{"truncated Zstandard frame magic"}
    }

    let magic = readLe32(frame.buffer)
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

    let size = cast(u64, readLe32(frame.buffer + 4))
    if size > frame.count - 8
    {
        fail InvalidFormatError{"truncated Zstandard skippable frame"}
    }

    return 8 + size
}

private func decodeFrame(result: *Array!{u8}, frame: [..] const u8, limit: u64)->u64 fail
{
    let header = try readHeader(frame)
    let start  = result.count
    if header.known and header.size > limit - start
    {
        fail UnsupportedFormatError{"Zstandard output exceeds the configured limit"}
    }

    // Keep eager allocation bounded while avoiding repeated growth for small multi-block frames.
    if header.known and header.size > MaxBlock and header.size <= MaxInitialDecodeReserve
    {
        result.reserve(start + header.size)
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
            result.grow(result.count + capacity)
            let destination = Swag.makeSlice(result.buffer + (result.count - history), history + capacity)
            result.count += try sequences.decode(destination, history, header.window, section.literals, block[section.consumed to], available < permitted)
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
                let destination = result.emplaceAddress(cast(u32, info.size))
                Memory.set(destination, block[0], info.size)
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

        if readLe32(frame.buffer + cursor) != contentChecksum(result.toSlice()[start to])
        {
            fail InvalidFormatError{"Zstandard frame checksum mismatch"}
        }

        cursor += 4
    }

    return cursor
}

// Read the frame boundary and check the upper bound before reserving a destination.
private func scanFrame!{TrackExact: bool}(frame: [..] const u8, header: FrameHeader, capacity: u64)->{consumed: u64, size: u64, inexact: bool} fail
{
    let maxBlock = Math.min(MaxBlock, header.window)
    var cursor   = header.consumed
    var required = header.known ? header.size : 0_u64
    var size     = required
    var inexact  = not header.known and not TrackExact
    if size > capacity
    {
        return {consumed: 0, size: 0, inexact: false}
    }

    for
    {
        let block = try readBlockHeader(frame, cursor, maxBlock)
        let bound = block.kind == 2 ? maxBlock : block.size
        if header.known
        {
            required -= Math.min(required, bound)
        }
        else
        {
            if bound > capacity - size
            {
                return {consumed: 0, size: 0, inexact: false}
            }

            size += bound
            #static if TrackExact
            {
                // Stored and run-length blocks provide exact sizes.
                inexact = inexact or block.kind == 2
            }
        }

        cursor = block.end
        if block.last
        {
            break
        }
    }

    if required
    {
        fail InvalidFormatError{"Zstandard frame decoded size mismatch"}
    }

    if header.checksum
    {
        if frame.count - cursor < 4
        {
            fail InvalidFormatError{"truncated Zstandard frame checksum"}
        }

        cursor += 4
    }

    return {consumed: cursor, size: size, inexact: inexact}
}

private func decodeParallelFrames!{Owned: bool}(result: *Array!{u8}, buffer: [..] const u8, limit: u64, allocator: Swag.IAllocator) fail
{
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
            if frame.count < 4 or readLe32(frame.buffer) != Magic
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
        if staged
        {
            workspace.reserve(planned)
        }
        else
        {
            result.grow(result.count + planned)
        }

        let destination = staged ? workspace.storage() : result.storage() + result.count
        try parallel for |ref ranges, destination, buffer, allocator| index in count
        {
            let context  = Swag.getContext()
            let previous = context.allocator
            context.allocator = allocator
            defer context.allocator = previous

            let range   = ranges[index]
            var segment = Array!{u8}{buffer: destination + range.outputStart, capacity: range.size}
            defer segment.buffer = null
            discard try decodeFrame(ref segment, buffer[range.packedStart until range.packedEnd], range.size)
            ranges[index].decoded = segment.count
        }

        if not inexact
        {
            result.count += planned
            continue
        }

        for range in ranges[until count]
        {
            let from = destination + range.outputStart
            #static if Owned
            {
                let target = result.storage() + result.count
                if target != from
                {
                    Memory.copyOverlapping(target, from, range.decoded)
                }

                result.count += range.decoded
            }
            else
            {
                result.add(Swag.makeSlice(from, range.decoded))
            }
        }
    }
}
