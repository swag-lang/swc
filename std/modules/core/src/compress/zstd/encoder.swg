#global #[Swag.StrictSafety]
#global namespace Compress.Zstd

internal struct EncodeTable!{Alphabet: u32, States: u32}
{
    first:   [Alphabet] u8
    inverse: [Alphabet, States] u8
    entries: [States] FseEntry
    log:     u32
}

internal func prepareEncoding!{Alphabet: u32, States: u32}(distribution: [..] const s16, log: u32)->EncodeTable!{Alphabet, States}
{
    var table: FseTable
    expect table.build(distribution, log)
    var result: #returntype
    result.log = log
    for state in States
    {
        let entry = table.entries[state]
        result.entries[state]      = entry
        result.first[entry.symbol] = cast(u8, state)
        let first = cast(u32, entry.base)
        let count = 1_u32 << entry.bits
        for next in first until first + count
        {
            result.inverse[entry.symbol, next] = cast(u8, state)
        }
    }

    return result
}

private const LiteralEncoding = #run prepareEncoding!{36, 64}(LiteralDistribution, 6)
private const OffsetEncoding  = #run prepareEncoding!{29, 32}(OffsetDistribution, 5)
private const MatchEncoding   = #run prepareEncoding!{53, 64}(MatchDistribution, 6)

private const NextStateBits        = 6_u32
private const TransitionWidthBits  = 3_u32
private const TransitionValueShift = NextStateBits + TransitionWidthBits
private const NextStateMask        = (1_u32 << NextStateBits) - 1
private const TransitionWidthMask  = (1_u32 << TransitionWidthBits) - 1

// Pack each reachable predefined transition for lookup by symbol and previous state.
private func packTransitions!{Alphabet: u32, States: u32}(encoding: EncodeTable!{Alphabet, States})->[Alphabet, States] u16
{
    var result: #returntype
    for symbol in Alphabet
    {
        for previous in States
        {
            let state = encoding.inverse[symbol, previous]
            let entry = encoding.entries[state]
            if entry.symbol == symbol
            {
                let delta = previous - cast(u32, entry.base)
                result[symbol, previous] = cast(u16, state | (cast(u32, entry.bits) << NextStateBits) | (delta << TransitionValueShift))
            }
        }
    }

    return result
}

private const LiteralTransitions = #run packTransitions!{36, 64}(LiteralEncoding)
private const OffsetTransitions  = #run packTransitions!{29, 32}(OffsetEncoding)
private const MatchTransitions   = #run packTransitions!{53, 64}(MatchEncoding)

private const SmallLiterals = #run
{
    var result: [64] u8
    for code in 25
    {
        let start = LiteralBase[code]
        for size in start until start + (1_u32 << LiteralExtra[code])
        {
            result[size] = cast(u8, code)
        }
    }

    return result
}

private const SmallMatches = #run
{
    var result: [131] u8
    for code in 43
    {
        let start = MatchBase[code]
        for size in start until start + (1_u32 << MatchExtra[code])
        {
            result[size] = cast(u8, code)
        }
    }

    return result
}

private struct Sequence
{
    literals: u32
    match:    u32
    offset:   u32
}

internal struct ReverseWriter
{
    bits:  u64
    width: u32
}

internal impl ReverseWriter
{
    #[Swag.Inline]
    mtd write!{Output}(output: *Output, value, count: u32)
        where ends output
        where never locks
    {
        .bits  |= cast(u64, value) << .width
        .width += count
        if .width >= 32
        {
            appendWord!{u32}(output, cast #wrap (u32, .bits))
            .bits  >>= 32
            .width -= 32
        }
    }

    // A group holds at most 56 bits. Keep fewer than 32 pending bits after each write.
    #[Swag.Inline]
    mtd writeWide!{Output}(output: *Output, value: u64, count: u32)
        where ends output
        where never locks
    {
        let combined = .bits | (value << .width)
        let total    = .width + count
        if total >= 64
        {
            appendWord!{u64}(output, combined)
            .bits  = value >> (64 - .width)
            .width = total - 64
        }
        else if total >= 32
        {
            appendWord!{u32}(output, cast #wrap (u32, combined))
            .bits  = combined >> 32
            .width = total - 32
        }
        else
        {
            .bits  = combined
            .width = total
        }
    }

    mtd finish!{Output}(output: *Output)
        where ends output
        where never locks
    {
        .write(output, 1, 1)
        .flush(output)
    }

    mtd flush!{Output}(output: *Output)
        where ends output
        where never locks
    {
        appendLittle(output, .bits, (.width + 7) >> 3)
        .bits  = 0
        .width = 0
    }
}

#[Swag.Inline]
internal func appendLittle!{Output}(output: *Output, value: u64, count: u32)
    where ends output
    where never locks
{
    #[Swag.Trusted("The loop writes all the new bytes")]
    {
        let bytes = output.emplaceSlice(count)
        for index in count
        {
            bytes[index] = Math.byteAt(value, index)
        }
    }
}

#[Swag.Inline]
private func appendWord!{T, Output}(output: *Output, value: T)
    where ends output
    where never locks
{
    #[Swag.Trusted("The word covers all the new bytes")]
    {
        Math.writeLittleEndian!{T}(output.emplaceSlice(#sizeof(T)), 0, value)
    }
}

#[Swag.Inline]
private func literalSymbol(length: u32)->u32
{
    return length < 64 ? cast(u32, SmallLiterals[length]) : 50 - Math.leadingZeros(length)
}

#[Swag.Inline]
private func matchSymbol(length: u32)->u32
{
    return length < 131 ? cast(u32, SmallMatches[length]) : 67 - Math.leadingZeros(length - 3)
}

private struct RepeatOffsets
{
    first:  u32 = 1
    second: u32 = 4
    third:  u32 = 8
}

private impl RepeatOffsets
{
    #[Swag.Inline]
    mtd encode(distance: u32, withLiterals: bool)->u32
    {
        // With no literals, repeat codes advance one position through the history.
        if withLiterals and distance == .first
        {
            return 1
        }

        var code = distance + 3
        if distance == .second
        {
            code = withLiterals ? 2 : 1
        }
        else
        {
            if distance == .third
            {
                code = withLiterals ? 3 : 2
            }
            else if not withLiterals and distance + 1 == .first
            {
                code = 3
            }

            .third = .second
        }

        .second = .first
        .first  = distance
        return code
    }
}

private struct AdaptiveTables
{
    literal: AdaptiveEncodeTable!{36}
    offset:  AdaptiveEncodeTable!{29}
    match:   AdaptiveEncodeTable!{53}
}

private struct BlockEncoder
{
    literals:  Array!{u8}
    sequences: Array!{Sequence}
    codes:     Array!{u32}
    encoded:   Array!{u8}

    // Reuse transition tables across blocks; the states reachable by each block are rewritten.
    adaptive: Array!{AdaptiveTables}
    huffman:  HuffmanEncoder
    repeats:  RepeatOffsets
}

private impl BlockEncoder
{
    // Encodes the bytes of `source` from `start`. Only [[FrameMatchFinder]] also looks for matches before `start`.
    mtd encode!{MatchFinder, RepeatDistances: bool}(source: [..] const u8, start: u64, level: CompressionLevel, finder: *MatchFinder)
    {
        let block = source[start until]
        .literals.clear()
        .sequences.clear()
        .codes.clear()
        .encoded.clear()
        if block.count < 5
        {
            return
        }

        #static if MatchFinder == BlockMatchFinder
        {
            finder.init(block.count)
        }
        else
        {
            finder.blockStart = start
        }

        let window = MatchFinder == BlockMatchFinder ? block : source

        #[Swag.Trusted("The copies below write the literals in their order, and 'truncate' cuts the rest")]
        {
            discard .literals.emplaceSlice(block.count)
        }

        let literals     = .literals.toSlice()
        var literalCount = 0_u64
        var repeats      = .repeats
        var literalStart = 0_u64
        let lastStart    = block.count - 4
        while literalStart <= lastStart
        {
            let match = finder.find(window, literalStart, lastStart, block.count)
            if not match.length
            {
                break
            }

            let size     = match.at - literalStart
            let distance = cast(u32, match.distance)
            let offset   = RepeatDistances ? repeats.encode(distance, size != 0) : distance + 3
            if size
            {
                // The following match has at least four bytes, so these word copies
                // fit both the source block and the reserved literal buffer.
                if size <= 4
                {
                    Slice.storeAt(literals, literalCount, Slice.loadAt!{u32}(block, literalStart))
                }
                else if size <= 8
                {
                    Slice.storeAt(literals, literalCount, Slice.loadAt!{u64}(block, literalStart))
                }
                else
                {
                    Slice.copy(literals[literalCount until literalCount + size], block[literalStart until match.at])
                }

                literalCount += size
            }

            .sequences.add({literals: cast(u32, size), match: cast(u32, match.length), offset: offset})
            literalStart = match.at + match.length
        }

        #static if RepeatDistances
        {
            .repeats = repeats
        }

        if not .sequences.count and level == .Fast
        {
            return
        }

        let tail = block.count - literalStart
        if tail
        {
            Slice.copy(literals[literalCount until literalCount + tail], block[literalStart until])
        }

        .literals.truncate(literalCount + tail)
        .writeLiterals(level)
        .writeSequences(level)
    }

    mtd writeLiterals(level: CompressionLevel)
    {
        let size = .literals.count
        if level != .Fast and size >= 64 and .huffman.write(ref .encoded, .literals.toSlice())
        {
            return
        }

        if size < 32
        {
            .encoded.add(cast(u8, size << 3))
        }
        else if size < 4096
        {
            appendLittle(ref .encoded, (size << 4) | 4, 2)
        }
        else
        {
            appendLittle(ref .encoded, (size << 4) | 12, 3)
        }

        .encoded.add(.literals.toSlice())
    }

    mtd writeSequences(level: CompressionLevel)
    {
        let count = .sequences.count
        if not count
        {
            .encoded.add(0)
            return
        }

        if count < 128
        {
            .encoded.add(cast(u8, count))
        }
        else if count < 0x7F00
        {
            .encoded.add(cast(u8, 128 + (count >> 8)))
            .encoded.add(Math.byteAt(count, 0))
        }
        else
        {
            .encoded.add(255)
            appendLittle(ref .encoded, count - 0x7F00, 2)
        }

        // Short sequence sections rarely recover the cost of describing new tables.
        if level != .Fast and count >= 128
        {
            .writeAdaptiveSequences()
            return
        }

        .encoded.add(0)
        .writeSequenceBits!{false}(.codes.toSlice())
    }

    mtd writeAdaptiveSequences()
    {
        var literalFrequencies: [36] u32
        var offsetFrequencies:  [29] u32
        var matchFrequencies:   [53] u32
        .codes.resize(.sequences.count)
        for index in .sequences.count
        {
            let sequence  = .sequences[index]
            let litCode   = literalSymbol(sequence.literals)
            let offCode   = 31 - Math.leadingZeros(sequence.offset)
            let matchCode = matchSymbol(sequence.match)
            .codes[index] = litCode | (offCode << 6) | (matchCode << 11)
            literalFrequencies[litCode] += 1
            offsetFrequencies[offCode]  += 1
            matchFrequencies[matchCode] += 1
        }

        let count = cast(u32, .sequences.count)
        let mode  = .encoded.count
        .encoded.add(0)

        if not .adaptive.count
        {
            .adaptive.resize(1)
        }

        let tables  = ref .adaptive[0]
        let literal = writeAdaptiveTable!{36}(ref .encoded, ref tables.literal, literalFrequencies, count)
        let offset  = writeAdaptiveTable!{29}(ref .encoded, ref tables.offset, offsetFrequencies, count)
        let match   = writeAdaptiveTable!{53}(ref .encoded, ref tables.match, matchFrequencies, count)
        .encoded[mode] = (literal << 6) | (offset << 4) | (match << 2)
        .writeSequenceBits!{true}(.codes.toSlice(), ref tables.literal, ref tables.offset, ref tables.match)
    }

    // Specialization keeps the predefined tables constant in the default path.
    #[Swag.Inline]
    mtd writeSequenceBits!{Adaptive: bool}(codes: [..] const u32,
                                           literalTable: maybe *const AdaptiveEncodeTable!{36} = null,
                                           offsetTable:  maybe *const AdaptiveEncodeTable!{29} = null,
                                           matchTable:   maybe *const AdaptiveEncodeTable!{53} = null)
    {
        // Each sequence has one offset field and three state transitions. The literal
        // and match-length extra bits are bounded both per sequence and per block.
        // Reserve eight more bytes for the final states and end marker.
        const MaxStateBits = 3 * Math.trailingZeros(AdaptiveStates)
        const MaxBaseBits  = CompactWindowLog + MaxStateBits
        let count   = .sequences.count
        let reserve = ((MaxBaseBits * count + Math.min(count * 32, MaxBlock) + 7) >> 3) + 8
        let start   = .encoded.count
        #[Swag.Trusted("The writer fills these bytes in their order, and 'truncate' cuts the rest")]
        {
            discard .encoded.emplaceSlice(reserve)
        }

        var destination = FixedOutput{bytes: .encoded.toSlice()[start until]}
        var bits: ReverseWriter
        var litState, offState, matchState: u32
        for reverseIndex in count
        {
            let sequence = .sequences[count - 1 - reverseIndex]
            let offset   = sequence.offset
            var litCode, offCode, matchCode: u32
            #static if Adaptive
            {
                let packedCodes = codes[count - 1 - reverseIndex]
                litCode   = packedCodes & 0x3F
                offCode   = (packedCodes >> 6) & 0x1F
                matchCode = (packedCodes >> 11) & 0x3F
            }
            else
            {
                litCode   = literalSymbol(sequence.literals)
                offCode   = 31 - Math.leadingZeros(offset)
                matchCode = matchSymbol(sequence.match)
            }

            let litWidth    = cast(u32, LiteralExtra[litCode])
            let matchWidth  = cast(u32, MatchExtra[matchCode])
            let lengthWidth = litWidth + matchWidth
            let extraWidth  = lengthWidth + offCode
            let extras      = cast(u64, sequence.literals - LiteralBase[litCode]) |
                              (cast(u64, sequence.match - MatchBase[matchCode]) << litWidth) |
                              (cast(u64, offset - (1_u32 << offCode)) << lengthWidth)
            var transition, transitionWidth: u32
            if reverseIndex
            {
                #static if Adaptive
                {
                    let lit       = cast(u32, literalTable!.packed[litCode, litState])
                    let off       = cast(u32, offsetTable!.packed[offCode, offState])
                    let match     = cast(u32, matchTable!.packed[matchCode, matchState])
                    let litMask   = lit >> AdaptiveStateBits
                    let offMask   = off >> AdaptiveStateBits
                    let matchMask = match >> AdaptiveStateBits
                    let offBits   = Math.countOnes(offMask)
                    let nextBits  = offBits + Math.countOnes(matchMask)
                    transitionWidth = nextBits + Math.countOnes(litMask)
                    transition      = (offState & offMask) |
                                      ((matchState & matchMask) << offBits) |
                                      ((litState & litMask) << nextBits)
                    litState   = lit & AdaptiveStateMask
                    offState   = off & AdaptiveStateMask
                    matchState = match & AdaptiveStateMask
                }
                else
                {
                    let lit      = cast(u32, LiteralTransitions[litCode, litState])
                    let off      = cast(u32, OffsetTransitions[offCode, offState])
                    let match    = cast(u32, MatchTransitions[matchCode, matchState])
                    let offBits  = (off >> NextStateBits) & TransitionWidthMask
                    let nextBits = offBits + ((match >> NextStateBits) & TransitionWidthMask)
                    transitionWidth = nextBits + ((lit >> NextStateBits) & TransitionWidthMask)
                    transition      = (off >> TransitionValueShift) |
                                      ((match >> TransitionValueShift) << offBits) |
                                      ((lit >> TransitionValueShift) << nextBits)
                    litState   = lit & NextStateMask
                    offState   = off & NextStateMask
                    matchState = match & NextStateMask
                }
            }
            else
            {
                litState   = (Adaptive ? literalTable!.first[litCode] : LiteralEncoding.first[litCode])
                offState   = (Adaptive ? offsetTable!.first[offCode] : OffsetEncoding.first[offCode])
                matchState = (Adaptive ? matchTable!.first[matchCode] : MatchEncoding.first[matchCode])
            }

            let width = transitionWidth + extraWidth
            if width <= 56
            {
                bits.writeWide(ref destination, cast(u64, transition) | (extras << transitionWidth), width)
            }
            else
            {
                bits.write(ref destination, transition, transitionWidth)
                bits.writeWide(ref destination, extras, extraWidth)
            }
        }

        bits.write(ref destination, matchState, (Adaptive ? matchTable!.log : MatchEncoding.log))
        bits.write(ref destination, offState, (Adaptive ? offsetTable!.log : OffsetEncoding.log))
        bits.write(ref destination, litState, (Adaptive ? literalTable!.log : LiteralEncoding.log))
        bits.finish(ref destination)
        .encoded.truncate(start + destination.count)
    }
}

private func isRepeated(block: [..] const u8)->bool
{
    let value   = block[0]
    let pattern = Math.Simd.splat(value)
    var index   = 0_u64
    while block.count - index >= 16
    {
        if Math.Simd.anyTrue(Slice.loadAt!{Math.Simd.U8x16}(block, index) != pattern)
        {
            return false
        }

        index += 16
    }

    for tail in index until block.count where block[tail] != value
    {
        return false
    }

    return true
}

// Selects the time spent compressing a Zstandard frame.
public enum CompressionLevel
{
    Fast                // Uses greedy matches and stored literals.
    Balanced            // Compresses literals when beneficial and adapts longer sequence sections.
    Compact             // Uses Balanced's entropy coding, searches up to 4 MiB back, and reuses match distances.
    BestCompression     // Uses Compact's search with a larger long-match index.
}

// Compresses `buffer` into an owned Zstandard frame with a content checksum.
//
// All levels use greedy matches. `level` selects the effort spent coding literals and
// sequences. `.Fast` skips match indexing for inputs of at least 1 KiB with no repeated sampled
// words, which can improve speed and produce larger output. Other blocks are stored verbatim
// when compression would increase their size. `.BestCompression` may use up to 768 KiB more in
// the match index per encoder than `.Compact`.
public func compress(buffer: [..] const u8, level = CompressionLevel.Fast)->Array!{u8}
{
    var result: #returntype
    appendLittle(ref result, Magic, 4)
    let size            = buffer.count
    let single          = size <= MaxBlock
    let repeatDistances = level == .Compact or level == .BestCompression
    let useFrameHistory = repeatDistances and size >= 65536
    let skipSearch      = level == .Fast and size >= 1024 and not hasRepeatedSparseWordSample(buffer)
    if skipSearch
    {
        // Raw blocks retain the input, so reserve their maximum frame size once.
        let blockCount = (size - 1) / MaxBlock + 1
        let overhead   = 18_u64 + blockCount * 3
        if size <= Swag.U64.Max - overhead
        {
            result.reserve(size + overhead)
        }
    }

    let sizeWidth = size < 256 ? 1_u32 : size < 65792 ? 2_u32 : size <= Swag.U32.Max ? 4_u32 : 8_u32
    let flags     = (Math.trailingZeros(sizeWidth) << 6) | (single ? 32 : 0) | 4
    result.add(cast(u8, flags))
    if not single
    {
        let windowLog = useFrameHistory ? Math.min(CompactWindowLog, 64 - Math.leadingZeros(size - 1)) : 17_u32
        result.add(cast(u8, (windowLog - 10) << 3))
    }

    appendLittle(ref result, sizeWidth == 2 ? size - 256 : size, sizeWidth)

    var encoder: BlockEncoder
    var finder:  BlockMatchFinder
    var history: FrameMatchFinder
    if useFrameHistory
    {
        history.init(size, largerLongIndex: level == .BestCompression)
    }

    var cursor = 0_u64
    for
    {
        let blockSize = Math.min(MaxBlock, size - cursor)
        let last      = cursor + blockSize == size
        let block     = buffer[cursor until cursor + blockSize]
        let lastBit   = last ? 1_u64 : 0_u64
        if blockSize > 1 and isRepeated(block)
        {
            appendLittle(ref result, (blockSize << 3) | 2 | lastBit, 3)
            result.add(block[0])
        }
        else if skipSearch
        {
            appendLittle(ref result, (blockSize << 3) | lastBit, 3)
            result.add(block)
        }
        else
        {
            let previousOffsets = encoder.repeats
            if useFrameHistory
            {
                encoder.encode!{FrameMatchFinder, true}(buffer[until cursor + blockSize], cursor, level, ref history)
            }
            else if repeatDistances
            {
                encoder.encode!{BlockMatchFinder, true}(buffer[until cursor + blockSize], cursor, level, ref finder)
            }
            else
            {
                encoder.encode!{BlockMatchFinder, false}(buffer[until cursor + blockSize], cursor, level, ref finder)
            }

            let packed = encoder.encoded.toSlice()
            if packed.count and packed.count < blockSize
            {
                appendLittle(ref result, (packed.count << 3) | 4 | lastBit, 3)
                result.add(packed)
            }
            else
            {
                // Stored blocks leave the decoder's repeat history alone.
                encoder.repeats = previousOffsets
                appendLittle(ref result, (blockSize << 3) | lastBit, 3)
                result.add(block)
            }
        }

        if last
        {
            break
        }

        cursor += blockSize
    }

    appendLittle(ref result, contentChecksum(buffer), 4)
    return result
}

// Compresses `buffer` into an owned sequence of Zstandard frames with content checksums.
//
// Uses the runtime worker pool to compress independent 1 MiB chunks at `level`. The
// frames appear in input order regardless of scheduling. Small buffers and calls under
// custom allocators use a single frame, as in [[Core.Compress.Zstd.compress]].
// [[Core.Compress.Zstd.decompress]] reads the complete sequence.
public func compressParallel(buffer: [..] const u8, level = CompressionLevel.Fast)->Array!{u8}
{
    const ChunkBytes = 1024_u64 * 1024
    if buffer.count <= ChunkBytes
    {
        return compress(buffer, level)
    }

    let allocator = Memory.workerAllocator()
    if not allocator
    {
        return compress(buffer, level)
    }

    var result: #returntype
    compressFrames(ref result, buffer, level, allocator)
    return result
}

// Compresses separate chunks of `buffer` on the worker pool, a batch at a time, and appends their frames to `result`.
//
// The allocator is a parameter, so that it is known to be apart from the frames that the tasks fill.
private func compressFrames(result: *Array!{u8}, buffer: [..] const u8, level: CompressionLevel, allocator: Swag.IAllocator)
{
    const ChunkBytes = 1024_u64 * 1024
    let batchSize = cast(u64, Hardware.processorShare(16))
    let chunkCount = (buffer.count - 1) / ChunkBytes + 1
    var first      = 0_u64
    while first < chunkCount
    {
        var frames: Array!{Array!{u8}}
        let count = Math.min(batchSize, chunkCount - first)
        frames.resize(count)
        for index in count
        {
            let start = (first + index) * ChunkBytes
            let size  = Math.min(ChunkBytes, buffer.count - start)
            let frame = compressChunkWithAllocator(buffer[start until start + size], level, allocator)
            frames.toSlice()[index] = #move frame
        }

        var size = result.count
        for index in count
        {
            size += frames[index].count
        }

        result.grow(size)
        for index in count
        {
            result.add(frames[index].toSlice())
        }

        first += count
    }
}

private func compressChunkWithAllocator(chunk: [..] const u8, level: CompressionLevel, allocator: Swag.IAllocator)->Array!{u8}
{
    var result: #returntype
    Memory.withAllocator(allocator)
    {
        compressChunk(ref result, chunk, level)
    }
    return result
}

private func compressChunk(frame: *Array!{u8}, chunk: [..] const u8, level: CompressionLevel)
{
    deref frame = #move compress(chunk, level)
}
