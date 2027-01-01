#global namespace Compress.Zstd

using Core.Errors

private const MinParallelBytes        = 1024_u64 * 1024
private func maxBufferedBytes()->u64 => Hardware.memoryShare(16 * MinParallelBytes)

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

private func decodeParallelFrames!{Output}(result: *Output, buffer: [..] const u8, limit: u64, allocator: Swag.IAllocator) fail
    where ends result
{
    const Owned         = Output == Array!{u8}
    let batchSize = cast(u64, Hardware.processorShare(16))
    let bufferedBytes = maxBufferedBytes()
    let maxKnownBytes = Owned ? bufferedBytes : Swag.U64.Max
    var workspace: Array!{u8}
    var offset = 0_u64
    while offset < buffer.count
    {
        var ranges: Array!{FrameRange}
        ranges.resize(batchSize)
        let start    = offset
        let capacity = limit - result.count
        let known    = Math.min(capacity, maxKnownBytes)
        let bounded  = Math.min(capacity, bufferedBytes)
        var inexact  = false
        var count    = 0_u64
        var planned  = 0_u64
        while count < batchSize and offset < buffer.count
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
                discard try decodeFixedFrame(ref segment, buffer[range.packedStart until range.packedEnd], range.size)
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
