#global namespace Compress.SnappyFrame

using Core.Errors

private const StreamId: [?] u8 = [0xFF, 6, 0, 0, 's', 'N', 'a', 'P', 'p', 'Y']
private const ChunkBytes       = 64_u64 * 1024
private const BatchSize        = 32_u64

private struct PackedChunk
{
    packed:   Array!{u8}
    checksum: u32
}

private struct Chunk
{
    start:    u64
    end:      u64
    size:     u64
    position: u64
    preamble: u64
    checksum: u32
    stored:   bool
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

    let allocator = Swag.getContext().allocator
    let allocatorType: typeinfo = Swag.Allocator
    if buffer.count >= 8 * ChunkBytes and
       Swag.workerCount() > 1 and
       allocator and
       Swag.kindOf(allocator) == allocatorType
    {
        try compressBatches(ref result, buffer, allocator)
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
{
    let stored = packed.count >= plain.count
    let body   = stored ? plain : packed
    let header = cast([*] u32, result.emplaceAddress(8))
    header[0] = Math.nativeToLittleEndian((cast(u32, body.count + 4) << 8) | (stored ? 1_u32 : 0_u32))
    header[1] = Math.nativeToLittleEndian(crc)
    result.add(body)
}

private func compressBatches(result: *Array!{u8}, buffer: [..] const u8, allocator: Swag.IAllocator) fail
{
    let chunks = (buffer.count - 1) / ChunkBytes + 1
    var first  = 0_u64
    while first < chunks
    {
        var output: [BatchSize] PackedChunk
        let count = Math.min(BatchSize, chunks - first)
        try parallel for |ref output, buffer, first, allocator| index in count
        {
            let offset = (first + index) * ChunkBytes
            let chunk  = buffer[offset until offset + Math.min(ChunkBytes, buffer.count - offset)]
            Memory.withAllocator(allocator)
            {
                output[index].packed = #move (try Snappy.compress(chunk))
            }

            output[index].checksum = checksum(chunk)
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
    try decodeStream!{true}(ref result, buffer, maxOutputSize)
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

    var result = Array!{u8}{buffer: output.buffer, capacity: output.count}
    defer result.buffer = null
    try decodeStream!{false}(ref result, buffer, output.count)
    return result.count
}

private func decodeStream!{Owned: bool}(result: *Array!{u8}, buffer: [..] const u8, limit: u64) fail
{
    if buffer.count < StreamId.count or not Slice.equals(buffer[until StreamId.count], StreamId)
    {
        fail InvalidFormatError{"missing Snappy stream identifier"}
    }

    #static if Owned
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

    let allocator  = Swag.getContext().allocator
    let allocatorType: typeinfo = Swag.Allocator
    let useWorkers = limit >= 8 * ChunkBytes and
                     Swag.workerCount() > 1 and
                     allocator and
                     Swag.kindOf(allocator) == allocatorType
    let batchLimit = useWorkers ? BatchSize : 1_u64
    var offset     = cast(u64, StreamId.count)
    while offset < buffer.count
    {
        var chunks: [BatchSize] Chunk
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

        var output = Swag.makeSlice(result.buffer, 0_u64)
        if decoded
        {
            result.grow(result.count + decoded)
            output = Swag.makeSlice(result.storage() + result.count, decoded)
        }

        if decoded >= 4 * ChunkBytes and count > 1
        {
            try parallel for |ref chunks, output, buffer| index in count
            {
                try decodeChunk(output, buffer, chunks[index])
            }
        }
        else
        {
            for chunk in chunks[until count]
            {
                try decodeChunk(output, buffer, chunk)
            }
        }

        result.count += decoded
    }
}

private func readChunk(buffer: [..] const u8, offset: *u64)->Chunk fail
{
    while deref offset < buffer.count
    {
        if buffer.count - deref offset < 4
        {
            fail InvalidFormatError{"truncated Snappy chunk header"}
        }

        let header = readLe32(buffer.buffer + deref offset)
        let kind   = header & 255
        let size   = cast(u64, header >> 8)
        let start  = deref offset + 4
        if size > buffer.count - start
        {
            fail InvalidFormatError{"truncated Snappy chunk"}
        }

        let end = start + size
        deref offset = end

        if kind >= 0x80
        {
            if kind == 0xFF and not Slice.equals(buffer[start until end], StreamId[4 to])
            {
                fail InvalidFormatError{"invalid Snappy stream identifier"}
            }

            continue
        }

        if kind > 1
        {
            fail UnsupportedFormatError{"reserved unskippable Snappy chunk"}
        }

        if size < 4
        {
            fail InvalidFormatError{"truncated Snappy chunk checksum"}
        }

        let body     = start + 4
        var decoded  = end - body
        var preamble = 0_u64
        if not kind
        {
            let raw = try Snappy.readHeader(buffer[body until end], Swag.U32.Max)
            decoded  = raw.size
            preamble = raw.end
        }

        if decoded > ChunkBytes
        {
            fail InvalidFormatError{"Snappy chunk exceeds 64 KiB"}
        }

        return {start: body, end: end, size: decoded, preamble: preamble,
                checksum: readLe32(buffer.buffer + start), stored: kind == 1}
    }

    return {}
}

private func decodeChunk(output: [..] u8, buffer: [..] const u8, chunk: Chunk) fail
{
    var plain  = output[chunk.position until chunk.position + chunk.size]
    let packed = buffer[chunk.start until chunk.end]
    if chunk.stored
    {
        if chunk.size
        {
            Memory.copy(plain.buffer, packed.buffer, chunk.size)
        }
    }
    else
    {
        try Snappy.decode(plain, packed, chunk.preamble)
    }

    if checksum(plain) != chunk.checksum
    {
        fail InvalidFormatError{"Snappy chunk checksum mismatch"}
    }
}

#[Swag.Inline]
private func checksum(bytes: [..] const u8)->u32
{
    return Swag.ror(Hash.crc32c(bytes), 15) + #wrap 0xA282EAD8_u32
}
