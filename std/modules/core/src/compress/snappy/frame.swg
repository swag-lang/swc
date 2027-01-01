#global #[Swag.StrictSafety]
#global namespace Compress.SnappyFrame

using Core.Errors

private const MinBatchSize     = 32_u32

private struct PackedChunk
{
    packed:   Array!{u8}
    checksum: u32
}

// Compresses `buffer` into an owned Snappy framed stream with independent 64 KiB chunks.
//
// Each chunk carries a CRC-32C checksum. Chunks are stored verbatim when compression would
// increase their size. Large buffers can encode chunks concurrently.
// Use [[Core.Compress.Snappy.compress]] for a single raw Snappy block.
//
// ```swag
// let packed = try Compress.SnappyFrame.compress("hello, hello, hello")
// let plain = try Compress.SnappyFrame.decompress(packed.toSlice(), maxOutputSize: 1024)
// ```
public func compress(buffer: [..] const u8)->Array!{u8} fail
{
    var result: #returntype
    result.add(StreamId)

    if buffer.count >= 8 * ChunkBytes and canUseWorkers()
    {
        compressBatches(ref result, buffer, unwrap Swag.getContext().allocator)
    }
    else
    {
        var offset = 0_u64
        while offset < buffer.count
        {
            let count  = Math.min(ChunkBytes, buffer.count - offset)
            let block  = buffer[offset until offset + count]
            let packed = try Snappy.compress(block)
            appendChunk(ref result, block, packed.toSlice(), checksum(block))
            offset += count
        }
    }

    return result
}

private func appendChunk(result: *Array!{u8}, plain, packed: [..] const u8, crc: u32)
    where ends result
{
    let stored = packed.count >= plain.count
    let body   = stored ? plain : packed
    var header: [8] u8
    Math.writeLittleEndian!{u32}(header, 0, (cast(u32, body.count + 4) << 8) | (stored ? 1_u32 : 0_u32))
    Math.writeLittleEndian!{u32}(header, 4, crc)
    result.add(header)
    result.add(body)
}

// The caller supplies the shared allocator; each turn fills its own block.
private func compressBatches(result: *Array!{u8}, buffer: [..] const u8, allocator: Swag.IAllocator)
    where ends result
{
    let chunks    = (buffer.count - 1) / ChunkBytes + 1
    var first     = 0_u64
    while first < chunks
    {
        let batchSize = cast(u64, Hardware.processorShare(MinBatchSize))
        var output: Array!{PackedChunk}
        let count = Math.min(batchSize, chunks - first)
        output.resize(count)
        for index in count
        {
            let offset = (first + index) * ChunkBytes
            let chunk  = buffer[offset until offset + Math.min(ChunkBytes, buffer.count - offset)]
            output.toSlice()[index] = packSnappyChunk(chunk, allocator)
        }

        for index in count
        {
            let offset = (first + index) * ChunkBytes
            let chunk  = buffer[offset until offset + Math.min(ChunkBytes, buffer.count - offset)]
            appendChunk(result, chunk, output[index].packed.toSlice(), output[index].checksum)
        }

        first += count
    }
}

private func packSnappyChunk(chunk: [..] const u8, allocator: Swag.IAllocator)->PackedChunk
{
    var result: PackedChunk
    Memory.withAllocator(allocator)
    {
        Snappy.appendSmallBlock(ref result.packed, chunk)
    }
    result.checksum = checksum(chunk)
    return result
}

// Decompresses a Snappy framed stream into an owned byte array.
//
// Accepts concatenated streams and skippable chunks. Each data chunk's checksum is verified.
// `maxOutputSize` limits the total decoded bytes. Large groups of independent chunks can
// decode concurrently. Malformed streams fail with [[Core.Errors.InvalidFormatError]].
// Reserved unskippable chunks and output beyond the limit fail with
// [[Core.Errors.UnsupportedFormatError]].
public func decompress(buffer: [..] const u8, maxOutputSize: u64)->Array!{u8} fail
{
    var result: #returntype
    try decodeStream(ref result, buffer, maxOutputSize)
    return result
}

// Decompresses a Snappy framed stream into `output` and returns the bytes written.
//
// The slices must be disjoint. Insufficient capacity fails with
// [[Core.Errors.UnsupportedFormatError]]. The call can modify `output` before failing.
// Successful calls preserve unused bytes. See [[Core.Compress.SnappyFrame.decompress]].
public func decompressInto(output: [..] u8, buffer: [..] const u8)->u64 fail
{
    if lzBuffersOverlap(output, buffer)
    {
        fail BadParameterError{}
    }

    var result = FixedOutput{bytes: output}
    try decodeStream(ref result, buffer, output.count)
    return result.count
}

private func decodeStream!{Output}(result: *Output, buffer: [..] const u8, limit: u64) fail
    where ends result
{
    if buffer.count < StreamId.count or not Slice.equals(buffer[until StreamId.count], StreamId)
    {
        fail InvalidFormatError{"missing Snappy stream identifier"}
    }

    #static if Output == Array!{u8}
    {
        if limit >= 8 * ChunkBytes
        {
            // Reserve a bounded prefix using sizes read from the validated chunk headers.
            // Full chunk decoding still checks the payload and checksum.
            const MinReserve = 16_u64 * 1024 * 1024
            const MaxReserve = 64_u64 * 1024 * 1024

            // Increase the budget only in proportion to the packed input.
            let scaled  = Math.min(buffer.count, MaxReserve / 2) * 2
            let budget  = Math.min(limit, Math.max(MinReserve, scaled))
            var scanned = cast(u64, StreamId.count)
            var size    = 0_u64
            while scanned < buffer.count and size < budget
            {
                let chunk = try readChunk(buffer, ref scanned)
                if chunk.size > limit - size
                {
                    fail UnsupportedFormatError{"Snappy output exceeds the configured limit"}
                }

                size += chunk.size
            }

            if size
            {
                result.reserve(Math.min(size, budget))
            }
        }
    }

    let useWorkers = limit >= 8 * ChunkBytes and canUseWorkers()
    let batchLimit = useWorkers ? cast(u64, Hardware.processorShare(MinBatchSize)) : 1_u64
    var offset     = cast(u64, StreamId.count)
    while offset < buffer.count
    {
        var chunks: Array!{Chunk}
        chunks.resize(batchLimit)
        var decoded = 0_u64
        var count   = 0_u64
        while count < batchLimit and offset < buffer.count
        {
            var chunk = try readChunk(buffer, ref offset)
            if not chunk.start
            {
                break
            }

            if chunk.size > limit - result.count - decoded
            {
                fail UnsupportedFormatError{"Snappy output exceeds the configured limit"}
            }

            chunk.position = decoded
            chunks[count]  = chunk
            decoded        += chunk.size
            count          += 1
        }

        if not count
        {
            break
        }

        let first = result.count
        #[Swag.Trusted("The chunks write all the bytes or fail, and nothing reads the output after a failure")]
        {
            discard result.emplaceSlice(decoded)
        }

        let output = result.toSlice()[first until]
        if decoded >= 4 * ChunkBytes and count > 1
        {
            try decodeBatch(output, buffer, chunks[until count])
        }
        else
        {
            for chunk in chunks[until count]
            {
                try decodeChunk(output, buffer, chunk)
            }
        }
    }
}

private func decodeBatch(output: [..] u8, buffer: [..] const u8, chunks: [..] const Chunk) fail
    where lends output
{
    // The positions are prefix sums of one batch of chunks, each up to `ChunkBytes` bytes.
    var places: Array!{Swag.Rect2}
    places.resize(chunks.count)
    for chunk, index in chunks
    {
        places[index] = {left: cast(u32, chunk.position), width: cast(u32, chunk.size), height: 1}
    }

    let parts = try Swag.rectsOf(output, output.count, places[until chunks.count])
    try parallel for |const parts, buffer, chunks| index in chunks.count
    {
        let part = parts[index]
        if part.count()
        {
            try decodeChunkInto(part[0], buffer, chunks[index])
        }
        else
        {
            let empty: [..] u8 = []
            try decodeChunkInto(empty, buffer, chunks[index])
        }
    }
}
