#global #[Swag.StrictSafety]
#global namespace Compress.Lz4Frame

using Core.Errors

private
{
    const FrameMagic              = 0x184D2204_u32
    const SkippableMagic          = 0x184D2A50_u32
    const SkippableMask           = 0xFFFFFFF0_u32
    const Independent             = 0x20_u8
    const BlockChecksum           = 0x10_u8
    const ContentSize             = 0x08_u8
    const ContentChecksum         = 0x04_u8
    const DictionaryId            = 0x01_u8
    const StoredBlock             = 0x80000000_u32
    const BlockSizeCode           = 5_u8
    const EncodeBlockSize         = 256_u64 * 1024
    const MinDecodeBatchSize      = 16_u32
    const MinInitialDecodeReserve = 128_u64 * 1024 * 1024

    struct FrameDescriptor
    {
        flags:     u8
        body:      u64
        blockSize: u64
        size:      u64
    }

    struct FrameBlock
    {
        field: u32
        start: u64
        end:   u64
        next:  u64
    }

    struct BlockPlan
    {
        packed:   FrameBlock
        start:    u64
        capacity: u64
        decoded:  u64
    }
}

// Compresses `buffer` into an owned LZ4 frame with independent 256 KiB blocks.
//
// The frame records the decoded size and a content checksum. A block is stored verbatim
// when compression would increase its size. Large frames can encode blocks concurrently.
// Use [[Core.Compress.Lz4.compress]] when the caller owns the framing and stores the decoded size.
//
// ```swag
// let frame = try Compress.Lz4Frame.compress("one LZ4 frame")
// let plain = try Compress.Lz4Frame.decompress(frame.toSlice(), maxOutputSize: 1024)
// ```
public func compress(buffer: [..] const u8)->Array!{u8} fail
{
    return try encode!{false}(buffer)
}

// Compresses `buffer` into an owned LZ4 frame using a deeper search in each block.
//
// Like [[Core.Compress.Lz4Frame.compress]], the result has independent 256 KiB blocks,
// the decoded size, and a content checksum. Uses the match search from
// [[Core.Compress.Lz4.compressCompact]]. Large frames can encode blocks concurrently.
public func compressCompact(buffer: [..] const u8)->Array!{u8} fail
{
    return try encode!{true}(buffer)
}

private func encode!{Compact: bool}(buffer: [..] const u8)->Array!{u8} fail
{
    const MinBlocks = Compact ? 4 : 8
    const Flags     = 0x40_u8 | Independent | ContentSize | ContentChecksum
    var result: #returntype
    var header: [15] u8
    Math.writeLittleEndian!{u32}(header, 0, FrameMagic)
    header[4] = Flags
    header[5] = BlockSizeCode << 4
    Math.writeLittleEndian!{u64}(header, 6, buffer.count)
    header[14] = headerChecksum(header[4 until 14])
    result.add(header)

    if buffer.count >= MinBlocks * EncodeBlockSize and canUseWorkers()
    {
        encodeParallelBlocks!{Compact}(ref result, buffer, unwrap Swag.getContext().allocator)
    }
    else
    {
        var offset = 0_u64
        while offset < buffer.count
        {
            let size   = Math.min(EncodeBlockSize, buffer.count - offset)
            let block  = buffer[offset until offset + size]
            let packed = try encodeBlock!{Compact}(block)
            appendBlock(ref result, block, packed.toSlice())
            offset += size
        }
    }

    var footer: [8] u8
    Math.writeLittleEndian!{u32}(footer, 4, checksum(buffer))
    result.add(footer)
    return result
}

#[Swag.Inline]
private func encodeBlock!{Compact: bool}(block: [..] const u8)->Array!{u8} fail
{
    #static if Compact
    {
        return try Lz4.compressCompact(block)
    }
    else
    {
        #assert(EncodeBlockSize == (1_u64 << 18))
        return try Lz4.encode!{LzBlockMatchFinder!{18, true}}(block)
    }
}

private func appendBlock(result: *Array!{u8}, block, packed: [..] const u8)
    where ends result
{
    let stored = packed.count >= block.count
    let data   = stored ? block : packed
    let length = cast(u32, data.count) | (stored ? StoredBlock : 0)
    var header: [4] u8
    Math.writeLittleEndian!{u32}(header, 0, length)
    result.add(header)
    result.add(data)
}

private func encodeParallelBlocks!{Compact: bool}(result: *Array!{u8}, buffer: [..] const u8, allocator: Swag.IAllocator)
    where ends result
{
    let batchSize = cast(u64, Hardware.processorShare(16))
    let blockCount = (buffer.count - 1) / EncodeBlockSize + 1
    var first      = 0_u64
    while first < blockCount
    {
        var packed: Array!{Array!{u8}}
        let count = Math.min(batchSize, blockCount - first)
        packed.resize(count)
        for index in count
        {
            let start = (first + index) * EncodeBlockSize
            let size  = Math.min(EncodeBlockSize, buffer.count - start)
            let blockOutput = encodeLz4Block!{Compact}(buffer[start until start + size], allocator)
            packed.toSlice()[index] = #move blockOutput
        }

        // Wait for the batch, then append blocks in frame order.
        for index in count
        {
            let start = (first + index) * EncodeBlockSize
            let size  = Math.min(EncodeBlockSize, buffer.count - start)
            appendBlock(result, buffer[start until start + size], packed[index].toSlice())
        }

        first += count
    }
}

private func encodeLz4Block!{Compact: bool}(block: [..] const u8, allocator: Swag.IAllocator)->Array!{u8}
{
    var result: #returntype
    Memory.withAllocator(allocator)
    {
        #static if Compact
        {
            Lz4.appendEncoded!{Lz4.ChainMatchFinder}(ref result, block)
        }
        else
        {
            Lz4.appendEncoded!{LzBlockMatchFinder!{18, true}}(ref result, block)
        }
    }
    return result
}

// Decompresses the LZ4 frames in `buffer` into an owned array.
//
// Accepts independent, linked, concatenated, and skippable frames, and validates every
// checksum and decoded size that is present. `maxOutputSize` limits total decoded bytes.
// Large independent frames can decode blocks concurrently in bounded batches.
// Malformed frames fail with [[Core.Errors.InvalidFormatError]]. External dictionaries,
// unsupported frame versions, and output beyond the limit fail with
// [[Core.Errors.UnsupportedFormatError]].
public func decompress(buffer: [..] const u8, maxOutputSize: u64)->Array!{u8} fail
{
    var result: #returntype
    try decodeFrames(ref result, buffer, maxOutputSize)
    return result
}

// Decompresses all LZ4 frames in `buffer` and returns the number of bytes written to `output`.
//
// The slices must be disjoint. Insufficient space fails with
// [[Core.Errors.UnsupportedFormatError]]. The call may modify `output` before failing.
// Successful calls leave bytes beyond the written range untouched. Large independent frames
// without a decoded size use a temporary buffer of up to 16 MiB when decoded concurrently.
public func decompressInto(output: [..] u8, buffer: [..] const u8)->u64 fail
{
    if lzBuffersOverlap(output, buffer)
    {
        fail BadParameterError{}
    }

    var result = FixedOutput{bytes: output}
    try decodeFrames(ref result, buffer, output.count)
    return result.count
}

private func decodeFrames!{Output}(result: *Output, buffer: [..] const u8, limit: u64) fail
    where ends result
{
    if not buffer.count
    {
        fail InvalidFormatError{"missing LZ4 frame"}
    }

    var offset = 0_u64
    while offset < buffer.count
    {
        let frame = buffer[offset to]
        if frame.count < 4
        {
            fail InvalidFormatError{"truncated LZ4 frame magic"}
        }

        let magic = Math.readLittleEndian!{u32}(frame, 0)
        if magic == FrameMagic
        {
            offset += try decodeFrame(result, frame, limit)
        }
        else if (magic & SkippableMask) == SkippableMagic
        {
            if frame.count < 8
            {
                fail InvalidFormatError{"truncated LZ4 skippable frame header"}
            }

            let size = cast(u64, Math.readLittleEndian!{u32}(frame, 4))
            if size > frame.count - 8
            {
                fail InvalidFormatError{"truncated LZ4 skippable frame"}
            }

            offset += 8 + size
        }
        else
        {
            fail InvalidFormatError{"invalid LZ4 frame magic"}
        }
    }
}

private func readDescriptor(frame: [..] const u8)->FrameDescriptor fail
{
    if frame.count < 7
    {
        fail InvalidFormatError{"truncated LZ4 frame descriptor"}
    }

    let flags = frame[4]
    if (flags >> 6) != 1
    {
        fail UnsupportedFormatError{"unsupported LZ4 frame version"}
    }

    let block    = frame[5]
    let sizeCode = (block >> 4) & 7
    if (flags & 2) or (block & 0x8F) or sizeCode < 4
    {
        fail InvalidFormatError{"invalid LZ4 frame descriptor flags"}
    }

    let hasSize       = (flags & ContentSize) != 0
    let hasDictionary = (flags & DictionaryId) != 0
    let body          = 7_u64 + (hasSize ? 8 : 0) + (hasDictionary ? 4 : 0)
    if frame.count < body
    {
        fail InvalidFormatError{"truncated LZ4 frame descriptor"}
    }

    if frame[body - 1] != headerChecksum(frame[4 until body - 1])
    {
        fail InvalidFormatError{"LZ4 frame header checksum mismatch"}
    }

    if hasDictionary
    {
        fail UnsupportedFormatError{"LZ4 frame requires an external dictionary"}
    }

    let size = hasSize ? Math.readLittleEndian!{u64}(frame, 6) : Swag.U64.Max
    return {flags: flags, body: body, blockSize: 1_u64 << (8 + 2 * sizeCode), size: size}
}

private func decodeFrame!{Output}(result: *Output, frame: [..] const u8, limit: u64)->u64 fail
    where ends result
{
    const Owned = Output == Array!{u8}
    let desc  = try readDescriptor(frame)
    let start = result.count
    if (desc.flags & ContentSize) and desc.size > limit - start
    {
        fail UnsupportedFormatError{"LZ4 output exceeds the configured limit"}
    }

    #static if Owned
    {
        // Avoid repeated block-sized growth while keeping untrusted size hints bounded.
        if (desc.flags & ContentSize) and
           desc.size > desc.blockSize and
           desc.size <= Hardware.memoryShare(MinInitialDecodeReserve)
        {
            result.reserve(start + desc.size)
        }
    }

    var offset = desc.body
    if (desc.flags & Independent) and
       Math.min(desc.size, limit - start) / desc.blockSize >= 8 and
       Swag.workerCount() > 1
    {
        #static if Owned
        {
            offset = try decodeParallelBlocks!{false}(result, frame, desc, limit)
        }
        else
        {
            if desc.flags & ContentSize
            {
                offset = try decodeParallelBlocks!{false}(result, frame, desc, limit)
            }
            else
            {
                offset = try decodeStagedParallelBlocks(result, frame, desc, limit)
            }
        }
    }

    for
    {
        let packed = try readBlock(frame, offset, desc)
        offset = packed.next
        if not packed.field
        {
            break
        }

        let block       = frame[packed.start until packed.end]
        let size        = block.count
        let frameOutput = result.count - start
        let permitted   = Math.min(desc.blockSize, desc.size - frameOutput)
        let available   = limit - result.count
        if packed.field & StoredBlock
        {
            if size > permitted
            {
                fail InvalidFormatError{"LZ4 stored block exceeds the declared decoded size"}
            }

            if size > available
            {
                fail UnsupportedFormatError{"LZ4 output exceeds the configured limit"}
            }

            result.add(block)
        }
        else
        {
            // Bound the scratch span even for a small frame with no advertised size.
            let blockLimit = decodedBlockBound(permitted, size)
            let capacity   = Math.min(available, blockLimit)
            let history    = (desc.flags & Independent) ? 0 : Math.min(frameOutput, cast(u64, Swag.U16.Max))
            let written    = result.count
            #[Swag.Trusted("The decoder writes these bytes in their order, and 'truncate' cuts the rest")]
            {
                discard result.emplaceSlice(capacity)
            }

            let destination = result.toSlice()[written - history until]
            result.truncate(written + try Lz4.decodeBlock!{false, not Owned}(destination, block, history, available < blockLimit))
        }
    }

    if (desc.flags & ContentSize) and result.count - start != desc.size
    {
        fail InvalidFormatError{"LZ4 frame decoded size mismatch"}
    }

    if desc.flags & ContentChecksum
    {
        offset = try checkDigest(frame, offset, result.toSlice()[start to])
    }

    return offset
}

#[Swag.Inline]
private func readBlock!{VerifyChecksum: bool = true}(frame: [..] const u8, offset: u64, desc: FrameDescriptor)->FrameBlock fail
{
    if frame.count - offset < 4
    {
        fail InvalidFormatError{"truncated LZ4 frame block header"}
    }

    let field = Math.readLittleEndian!{u32}(frame, offset)
    let start = offset + 4
    let size  = cast(u64, field & ~StoredBlock)
    if size > desc.blockSize or size > frame.count - start
    {
        fail InvalidFormatError{"LZ4 frame block exceeds its declared or available size"}
    }

    let end  = start + size
    var next = end
    if field and (desc.flags & BlockChecksum)
    {
        #static if VerifyChecksum
        {
            next = try checkDigest(frame, end, frame[start until end])
        }
        else
        {
            if frame.count - end < 4
            {
                fail InvalidFormatError{"truncated LZ4 frame checksum"}
            }

            next += 4
        }
    }

    return {field: field, start: start, end: end, next: next}
}

#[Swag.Inline]
private func decodedBlockBound(blockSize, packedSize: u64)->u64
{
    // Each extension byte can add at most 255 decoded bytes.
    return Math.min(blockSize, packedSize * 255 + 254)
}

// Only a caller-provided output with unknown compressed block sizes needs scratch storage.
private func decodeStagedParallelBlocks(result: *FixedOutput, frame: [..] const u8, desc: FrameDescriptor, limit: u64)->u64 fail
    where ends result
{
    var workspace: Array!{u8}
    return try decodeParallelBlocks!{true}(result, frame, desc, limit, ref workspace)
}

private func decodeParallelBlocks!{Staged: bool, Output}(result: *Output, frame: [..] const u8, desc: FrameDescriptor, limit: u64, workspace: maybe *Array!{u8} = null)->u64 fail
    where ends result
    where ends workspace
    where workspace apart from result
{
    const MinBlocks       = 4_u64
    const MinUnknownBytes = 16_u64 * 1024 * 1024
    let processorBlocks = cast(u64, Hardware.processorShare(MinDecodeBatchSize))
    let minimumBlocks = cast(u32, Math.max(cast(u64, MinDecodeBatchSize), MinUnknownBytes / desc.blockSize))
    let memoryBlocks = Hardware.itemShare(minimumBlocks, desc.blockSize)
    let maxBlocks = Math.min(processorBlocks, (desc.flags & ContentSize) ? processorBlocks : memoryBlocks)
    let frameStart = result.count
    var offset     = desc.body
    for
    {
        let remaining = Math.min(desc.size - (result.count - frameStart), limit - result.count)
        let slots     = Math.min(maxBlocks, remaining / desc.blockSize)
        if slots < MinBlocks
        {
            break
        }

        var blocks: Array!{BlockPlan}
        blocks.resize(maxBlocks)
        var count     = 0_u64
        var reserved  = 0_u64
        var allStored = Staged
        var next      = offset
        while count < slots
        {
            let packed = try readBlock!{false}(frame, next, desc)
            if not packed.field
            {
                break
            }

            let size     = packed.end - packed.start
            let stored   = (packed.field & StoredBlock) != 0
            let capacity = stored ? size : decodedBlockBound(desc.blockSize, size)
            #static if Staged
            {
                allStored = allStored and stored
            }

            blocks[count] = {packed: packed, start: reserved, capacity: capacity}
            count         += 1
            reserved      += capacity
            next          = packed.next
        }

        if count < MinBlocks or reserved < 256 * 1024
        {
            break
        }

        // Stored blocks have exact sizes. Unknown compressed sizes need staging
        // before writing into a caller buffer so short blocks leave its tail intact.
        let requiresStaging = Staged and not allStored
        let first = result.count
        #[Swag.Trusted("Each block writes its part, and only what it wrote is kept")]
        {
            if requiresStaging
            {
                let staging = unwrap workspace
                staging.clear()
                discard staging.emplaceSlice(reserved)
            }
            else
            {
                discard result.emplaceSlice(reserved)
            }
        }

        let destination = requiresStaging ? (unwrap workspace).toSlice() : result.toSlice()[first until]

        // The layout pass checks that each digest exists. Workers verify the bytes before decoding.
        let verifyBlocks = (desc.flags & BlockChecksum) != 0
        try decodeBlockBatch(destination, frame, blocks[until count], verifyBlocks)

        if requiresStaging
        {
            let stagedOutput = (unwrap workspace).toSlice()
            for block in blocks[until count]
            {
                result.add(stagedOutput[block.start until block.start + block.decoded])
            }
        }
        else if not allStored
        {
            let packedOutput = result.toSlice()[first until]
            // Short blocks leave gaps. Close them in order so later slots remain readable.
            var kept = 0_u64
            for block in blocks[until count]
            {
                if kept != block.start
                {
                    Slice.copyOverlapping(packedOutput[kept until kept + block.decoded], packedOutput[block.start until block.start + block.decoded])
                }

                kept += block.decoded
            }

            result.truncate(first + kept)
        }

        offset = next
    }

    return offset
}

private func checkDigest(frame: [..] const u8, offset: u64, bytes: [..] const u8)->u64 fail
{
    if frame.count - offset < 4
    {
        fail InvalidFormatError{"truncated LZ4 frame checksum"}
    }

    if Math.readLittleEndian!{u32}(frame, offset) != checksum(bytes)
    {
        fail InvalidFormatError{"LZ4 frame checksum mismatch"}
    }

    return offset + 4
}

private func headerChecksum(bytes: [..] const u8)->u8 => cast(u8, (checksum(bytes) >> 8) & 255)

// LZ4 frame descriptors and payloads use XXH32 with a zero seed.
#[Swag.Safety(.Overflow, false)]
private func checksum(bytes: [..] const u8)->u32
{
    const Prime1 = 0x9E3779B1_u32
    const Prime2 = 0x85EBCA77_u32
    const Prime3 = 0xC2B2AE3D_u32
    const Prime4 = 0x27D4EB2F_u32
    const Prime5 = 0x165667B1_u32

    var offset = 0_u64
    var hash   = Prime5
    if bytes.count >= 16
    {
        #static if BIG_ENDIAN
        {
            var lane0 = Prime1 + #wrap Prime2
            var lane1 = Prime2
            var lane2 = 0_u32
            var lane3 = 0_u32 - #wrap Prime1
            while bytes.count - offset >= 16
            {
                lane0  = Swag.rol(lane0 + Math.readLittleEndian!{u32}(bytes, offset) * Prime2, 13) * Prime1
                lane1  = Swag.rol(lane1 + Math.readLittleEndian!{u32}(bytes, offset + 4) * Prime2, 13) * Prime1
                lane2  = Swag.rol(lane2 + Math.readLittleEndian!{u32}(bytes, offset + 8) * Prime2, 13) * Prime1
                lane3  = Swag.rol(lane3 + Math.readLittleEndian!{u32}(bytes, offset + 12) * Prime2, 13) * Prime1
                offset += 16
            }

            hash = Swag.rol(lane0, 1) + Swag.rol(lane1, 7) + Swag.rol(lane2, 12) + Swag.rol(lane3, 18)
        }
        else
        {
            let factor1 = Math.Simd.splat(Prime1)
            let factor2 = Math.Simd.splat(Prime2)
            var state   = cast(Math.Simd.U32x4, [Prime1 + #wrap Prime2, Prime2, 0_u32, 0_u32 - #wrap Prime1])
            while bytes.count - offset >= 64
            {
                let first  = Slice.loadAt!{Math.Simd.U32x4}(bytes, offset) * factor2
                let second = Slice.loadAt!{Math.Simd.U32x4}(bytes, offset + 16) * factor2
                let third  = Slice.loadAt!{Math.Simd.U32x4}(bytes, offset + 32) * factor2
                let fourth = Slice.loadAt!{Math.Simd.U32x4}(bytes, offset + 48) * factor2
                state  = Math.rol(state + first, 13) * factor1
                state  = Math.rol(state + second, 13) * factor1
                state  = Math.rol(state + third, 13) * factor1
                state  = Math.rol(state + fourth, 13) * factor1
                offset += 64
            }

            while bytes.count - offset >= 16
            {
                let input = Slice.loadAt!{Math.Simd.U32x4}(bytes, offset)
                state  = Math.rol(state + input * factor2, 13) * factor1
                offset += 16
            }

            var lanes: [4] u32
            Slice.storeAt(lanes, 0, state)
            hash = Swag.rol(lanes[0], 1) + Swag.rol(lanes[1], 7) + Swag.rol(lanes[2], 12) + Swag.rol(lanes[3], 18)
        }
    }

    hash += cast #wrap (u32, bytes.count)
    while bytes.count - offset >= 4
    {
        hash   = Swag.rol(hash + Math.readLittleEndian!{u32}(bytes, offset) * Prime3, 17) * Prime4
        offset += 4
    }

    for index in offset until bytes.count
    {
        hash = Swag.rol(hash + cast(u32, bytes[index]) * Prime5, 11) * Prime1
    }

    hash = (hash ^ (hash >> 15)) * Prime2
    hash = (hash ^ (hash >> 13)) * Prime3
    return hash ^ (hash >> 16)
}

// Sends each block's output range to exactly one worker.
private func decodeBlockBatch(destination: [..] u8, frame: [..] const u8, blocks: [..] BlockPlan, verifyBlocks: bool) fail
    where lends destination
    where lends blocks
{
    // The positions are prefix sums of one batch of blocks, each up to 4 MiB.
    var places: Array!{Swag.Rect2}
    places.resize(blocks.count)
    for block, index in blocks
    {
        places[index] = {left: cast(u32, block.start), width: cast(u32, block.capacity), height: 1}
    }

    let parts = try Swag.rectsOf(destination, destination.count, places[until blocks.count])
    try parallel for |blocks, const parts, frame, verifyBlocks| index in blocks.count
    {
        let packed = blocks[index].packed
        let source = frame[packed.start until packed.end]
        let tile = parts[index]
        if verifyBlocks
        {
            discard try checkDigest(frame, packed.end, source)
        }

        if packed.field & StoredBlock
        {
            if source.count
            {
                Slice.copy(tile[0], source)
            }

            blocks[index].decoded = source.count
        }
        else
        {
            blocks[index].decoded = try Lz4.decodeBlock!{false}(tile[0], source, 0)
        }
    }
}
