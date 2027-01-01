#global #[Swag.StrictSafety]
#global public
#global namespace Compress.Snappy

using Core.Errors

private alias WideMatchFinder = LzWindowMatchFinder!{22_u32, u32}

// The default Snappy search favors a smaller table for throughput.
private alias SnappyMatchFinder        = LzBlockMatchFinder!{32, true, 8192}
private alias SnappyFastMatchFinder    = LzBlockMatchFinder!{32, true, 16384, 4}
private alias SnappyFastestMatchFinder = LzBlockMatchFinder!{32, true, 16384, 1}

// Compresses `buffer` into an owned Snappy raw block with a decoded-size preamble.
//
// The block has no stream framing or checksum. Inputs above `Swag.U32.Max` bytes fail with
// [[Core.Errors.UnsupportedFormatError]]. Empty input produces a one-byte preamble.
//
// ```swag
// let packed = try Compress.Snappy.compress("hello, hello, hello")
// let output = try Compress.Snappy.decompress(packed.toSlice(), maxOutputSize: 1024)
// ```
func compress(buffer: [..] const u8)->Array!{u8} fail
{
    if buffer.count <= 64 * 1024
    {
        return try encode!{LzBlockMatchFinder!{16}}(buffer)
    }

    return try encode!{SnappyMatchFinder}(buffer)
}

// Compresses `buffer` into a Snappy raw block with sparser match searches for higher throughput.
//
// Inputs larger than 8 KiB with no repeated sampled words skip match indexing. Smaller inputs
// use the default search. The result uses the same raw block format and decoder and can be larger
// than [[Core.Compress.Snappy.compress]].
func compressFast(buffer: [..] const u8)->Array!{u8} fail
{
    return try compressFastWithFinder!{SnappyFastMatchFinder}(buffer)
}

// Compresses a Snappy raw block with a more aggressive throughput preset.
//
// Inputs up to 8 KiB use the default search. Larger inputs with no repeated sampled words skip
// match indexing. Other inputs use a sparser match search than [[Core.Compress.Snappy.compressFast]]
// and can produce larger blocks. Inputs above `Swag.U32.Max` bytes fail with
// [[Core.Errors.UnsupportedFormatError]]. The result uses the same raw block format and decoder.
func compressFastest(buffer: [..] const u8)->Array!{u8} fail
{
    return try compressFastWithFinder!{SnappyFastestMatchFinder}(buffer)
}

private func compressFastWithFinder!{Finder}(buffer: [..] const u8)->Array!{u8} fail
{
    if buffer.count <= 8 * 1024
    {
        return try compress(buffer)
    }

    if buffer.count <= Swag.U32.Max and not hasRepeatedWordSample(buffer)
    {
        var result: Array!{u8}
        result.reserve(buffer.count + 10)
        writeSize(ref result, buffer.count)
        writeLiterals(ref result, buffer)
        return result
    }

    return try encode!{Finder}(buffer)
}

// Compresses `buffer` into a Snappy raw block using a wider match window.
//
// Searches up to 4 MiB back for repeated data and can spend more CPU time than
// [[Core.Compress.Snappy.compress]]. Inputs up to 64 KiB use the default search.
// The same input limit applies. The result uses the raw block format and decodes with
// [[Core.Compress.Snappy.decompress]].
func compressCompact(buffer: [..] const u8)->Array!{u8} fail
{
    if buffer.count <= 64 * 1024
    {
        return try compress(buffer)
    }

    return try encode!{WideMatchFinder}(buffer)
}

private func encode!{Finder}(buffer: [..] const u8)->Array!{u8} fail
{
    if buffer.count > Swag.U32.Max
    {
        fail UnsupportedFormatError{"Snappy input exceeds the block size limit"}
    }

    var result: Array!{u8}
    appendBlock!{Finder}(ref result, buffer)
    return result
}

// Appends one raw Snappy block of at most 64 KiB using the encoder for small blocks.
internal func appendSmallBlock(result: *Array!{u8}, buffer: [..] const u8)
    where ends result
{
    Swag.assert(buffer.count <= 64 * 1024)
    appendBlock!{LzBlockMatchFinder!{16}}(result, buffer)
}

private func appendBlock!{Finder}(result: *Array!{u8}, buffer: [..] const u8)
    where ends result
    where drops Finder
{
    writeSize(result, buffer.count)
    encodeTags!{Finder}(result, buffer)
}

// Compresses `buffer` into one Snappy raw block using the runtime worker pool.
//
// Large inputs can encode separate 1 MiB regions concurrently. Inputs with no repeated sampled
// words skip match indexing and can produce larger output. The size preamble covers the entire
// block. Small inputs, serial runtimes and custom allocators use
// [[Core.Compress.Snappy.compress]], including its input size limit.
func compressParallel(buffer: [..] const u8)->Array!{u8} fail
{
    const ChunkBytes = 1024_u64 * 1024
    if buffer.count < 4 * ChunkBytes or buffer.count > Swag.U32.Max or not canUseWorkers()
    {
        return try compress(buffer)
    }

    var result: #returntype
    writeSize(ref result, buffer.count)
    if not hasRepeatedSparseWordSample(buffer)
    {
        writeLiterals(ref result, buffer)
        return result
    }

    compressRegions(ref result, buffer, unwrap Swag.getContext().allocator)
    return result
}

// Encodes separate regions of `buffer` on the worker pool, a batch at a time, and appends them to `result`.
//
// The allocator is a parameter, so that it is known to be apart from the packets that the tasks fill.
private func compressRegions(result: *Array!{u8}, buffer: [..] const u8, allocator: Swag.IAllocator)
{
    const ChunkBytes = 1024_u64 * 1024
    const MinBatchSize = 16_u32
    let chunkCount = (buffer.count - 1) / ChunkBytes + 1
    var first      = 0_u64
    while first < chunkCount
    {
        let batchSize = cast(u64, Hardware.processorShare(MinBatchSize))
        var packed: Array!{Array!{u8}}
        let count = Math.min(batchSize, chunkCount - first)
        packed.resize(count)
        for index in count
        {
            let start = (first + index) * ChunkBytes
            let size  = Math.min(ChunkBytes, buffer.count - start)
            let packedChunk = encodeSnappyChunk(buffer[start until start + size], allocator)
            packed.toSlice()[index] = #move packedChunk
        }

        var total = result.count
        for index in count
        {
            total += packed[index].count
        }

        result.grow(total)
        for index in count
        {
            result.add(packed[index].toSlice())
            packed[index].free()
        }

        first += count
    }
}

private func encodeSnappyChunk(buffer: [..] const u8, allocator: Swag.IAllocator)->Array!{u8}
{
    var result: #returntype
    Memory.withAllocator(allocator)
    {
        encodeTags!{SnappyMatchFinder}(ref result, buffer)
    }
    return result
}

private func writeSize(result: *Array!{u8}, sizeInBytes: u64)
{
    var size = sizeInBytes
    while size >= 128
    {
        result.add(cast(u8, (size & 127) | 128))
        size >>= 7
    }

    result.add(cast(u8, size))
}

private func encodeTags!{Finder}(result: *Array!{u8}, buffer: [..] const u8)
{
    var literalStart = 0_u64
    if buffer.count >= 5
    {
        var finder: Finder
        finder.init(buffer.count)
        let lastStart = buffer.count - 4
        while literalStart <= lastStart
        {
            let match = finder.find(buffer, literalStart, lastStart, buffer.count)
            if not match.length
            {
                break
            }

            writeLiterals(result, buffer[literalStart until match.at])
            if Finder == WideMatchFinder and match.distance > Swag.U16.Max
            {
                writeFarCopies(result, match.distance, match.length)
            }
            else
            {
                writeCopies(result, match.distance, match.length)
            }

            literalStart = match.at + match.length
        }
    }

    writeLiterals(result, buffer[literalStart to])
}

// Decodes one Snappy raw block into an owned array.
//
// `maxOutputSize` limits the bytes allocated for the result. A block that exceeds the limit
// fails with [[Core.Errors.UnsupportedFormatError]]. Malformed blocks fail with
// [[Core.Errors.InvalidFormatError]].
func decompress(buffer: [..] const u8, maxOutputSize: u64 = Swag.U32.Max)->Array!{u8} fail
{
    let header = try readHeader(buffer, maxOutputSize)
    var result: Array!{u8}
    if header.size
    {
        result.reserve(header.size)
        #[Swag.Trusted("The decoder writes every byte or fails, and the array goes no further when it fails")]
        {
            result.resizeUninitialized(header.size)
        }
    }

    try decode(result.toSlice(), buffer, header.end)
    return result
}

// Decodes one Snappy raw block into `output` and returns the number of bytes written.
//
// Input and output must be disjoint. Overlap fails with [[Core.Errors.BadParameterError]].
// An undersized output fails with [[Core.Errors.UnsupportedFormatError]]. A malformed block
// fails with [[Core.Errors.InvalidFormatError]] and can leave a partially written output.
// Bytes past the size in the preamble are left untouched.
func decompressInto(output: [..] u8, buffer: [..] const u8)->u64 fail
{
    if lzBuffersOverlap(output, buffer)
    {
        fail BadParameterError{}
    }

    let header = try readHeader(buffer, output.count)
    try decode(output[until header.size], buffer, header.end)
    return header.size
}

internal func readHeader(buffer: [..] const u8, maxOutputSize: u64)->struct { size: u64, end: u64 } fail
{
    var size = 0_u64
    for offset in Math.min(buffer.count, 5_u64)
    {
        let byte = buffer[offset]
        size |= cast(u64, byte & 127) << (offset * 7)
        if byte < 128
        {
            if size > Swag.U32.Max
            {
                fail InvalidFormatError{"Snappy decoded size overflows 32 bits"}
            }

            if size > maxOutputSize
            {
                fail UnsupportedFormatError{"Snappy decoded size exceeds the output limit"}
            }

            // Even the densest copy emits fewer than 32 bytes per input byte.
            if (size + 31) / 32 > buffer.count - offset - 1
            {
                fail InvalidFormatError{"Snappy block cannot produce its declared output size"}
            }

            return {size: size, end: offset + 1}
        }
    }

    fail InvalidFormatError{"Snappy block is missing a complete size preamble"}
}

// Masks, supplemental distance bits, lengths and input widths for the three copy forms.
private const CopyTags = #run
{
    var result: [256] u64
    for tag in cast(u32, result.count)
    {
        let kind = tag & 3
        if not kind
        {
            continue
        }

        let mask   = kind == 1 ? 0xFF_u64 : kind == 2 ? 0xFFFF_u64 : 0xFFFF_FFFF_u64
        let top    = kind == 1 ? ((tag & 0xE0) << 3) : 0
        let length = kind == 1 ? ((tag >> 2) & 7) + 4 : (tag >> 2) + 1
        let width  = 1_u64 << (kind - 1)
        result[tag] = (mask << 32) | (top << 16) | (length << 8) | width
    }

    return result
}

internal func decode(output: [..] u8, buffer: [..] const u8, start: u64) fail
{
    var offset  = start
    var written = 0_u64
    while offset < buffer.count
    {
        let tag = buffer[offset]
        offset += 1
        let kind = tag & 3
        if not kind
        {
            // A short literal fits in one vector when both slices have room.
            if tag < 64 and buffer.count - offset >= 16 and output.count - written >= 16
            {
                let length = cast(u64, tag >> 2) + 1
                Slice.storeAt(output, written, Slice.loadAt!{Math.Simd.U8x16}(buffer, offset))
                offset  += length
                written += length
                continue
            }

            var length = cast(u64, tag >> 2) + 1
            if length > 60
            {
                let width = length - 60
                if width > buffer.count - offset
                {
                    fail InvalidFormatError{"Snappy block ends inside a literal length"}
                }

                length = 1
                for index in width
                {
                    length += cast(u64, buffer[offset + index]) << (index * 8)
                }

                offset += width
            }

            if length > buffer.count - offset or length > output.count - written
            {
                fail InvalidFormatError{"Snappy literals exceed the input or output size"}
            }

            Slice.copy(output[written until written + length], buffer[offset until offset + length])
            offset  += length
            written += length
            continue
        }

        let entry = CopyTags[tag]
        let width = entry & 255
        if width > buffer.count - offset
        {
            fail InvalidFormatError{"Snappy block ends inside a copy offset"}
        }

        let length = (entry >> 8) & 255
        var word: u64
        if buffer.count - offset >= 4
        {
            word = Math.readLittleEndian!{u32}(buffer, offset)
        }
        else if width == 1
        {
            word = buffer[offset]
        }
        else
        {
            word = Math.readLittleEndian!{u16}(buffer, offset)
        }

        let distance = (word & (entry >> 32)) | ((entry >> 16) & 0xFFFF)
        offset += width

        let remaining = output.count - written
        if not distance or distance > written or length > remaining
        {
            fail InvalidFormatError{"Snappy copy exceeds the available history or output size, or has a zero offset"}
        }

        if length <= 16 and distance >= 16 and remaining >= 16
        {
            // The source is already decoded. Later tags overwrite any bytes past this match.
            Slice.storeAt(output, written, Slice.loadAt!{Math.Simd.U8x16}(output, written - distance))
        }
        else
        {
            copyLzMatch(output, written, distance, length)
        }

        written += length
    }

    if written != output.count
    {
        fail InvalidFormatError{"Snappy decoded size disagrees with the preamble"}
    }
}

#[Swag.Inline]
private func writeLiterals(result: *Array!{u8}, literals: [..] const u8)
{
    if not literals.count
    {
        return
    }

    let lengthField = cast(u32, literals.count - 1)
    let width       = lengthField < 60 ? 0_u32 : (39 - Math.leadingZeros(lengthField)) / 8
    let size        = 1 + width + literals.count
    let start       = result.count
    #[Swag.Trusted("The lines below write the tag, the bytes of the length and the literals, which are all the bytes")]
    {
        discard result.emplaceSlice(size)
    }

    let output = result.toSlice()[start until]
    if not width
    {
        output[0] = cast(u8, lengthField << 2)
    }
    else
    {
        output[0] = cast(u8, (59 + width) << 2)
        for index in width
        {
            output[1 + index] = Math.byteAt(lengthField, index)
        }
    }

    Slice.copy(output[1 + width until], literals)
}

#[Swag.Inline]
private func writeCopies(result: *Array!{u8}, distance, length: u64)
{
    // Each group of up to 64 bytes uses at most three bytes on the wire.
    let start = result.count
    #[Swag.Trusted("The loop below writes the bytes from the start, and 'truncate' cuts what it did not write")]
    {
        discard result.emplaceSlice(((length + 63) / 64) * 3)
    }

    let output    = result.toSlice()
    let low       = Math.byteAt(distance, 0)
    let high      = Math.byteAt(distance, 1)
    var at        = start
    var remaining = length
    while remaining
    {
        let amount = Math.min(remaining, 64_u64)
        if distance < 2048 and amount >= 4 and amount <= 11
        {
            output[at]     = cast(u8, ((distance >> 8) << 5) | ((amount - 4) << 2) | 1)
            output[at + 1] = low
            at             += 2
        }
        else
        {
            output[at]     = cast(u8, ((amount - 1) << 2) | 2)
            output[at + 1] = low
            output[at + 2] = high
            at             += 3
        }

        remaining -= amount
    }

    result.truncate(at)
}

private func writeFarCopies(result: *Array!{u8}, distance, length: u64)
{
    // The full-width offset form takes five bytes for each group of up to 64 decoded bytes.
    var remaining = length
    while remaining
    {
        let amount = Math.min(remaining, 64_u64)
        var tag: [5] u8
        tag[0] = cast(u8, ((amount - 1) << 2) | 3)
        Math.writeLittleEndian!{u32}(tag, 1, cast(u32, distance))
        result.add(tag)
        remaining -= amount
    }
}
