#global #[Swag.StrictSafety]

// @LICENCE: MIT
// @ORIGIN: miniz, https://github.com/richgel999/miniz
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#miniz

#global namespace Compress
#global #[Swag.Safety(.Overflow, false)]

using Core.Errors, Math

internal
{
    // Symbol and number of extra bits of each match length, from the shortest.
    const LenSym = #run
    {
        var result: [256] u16
        var symbol = 0_u32
        for index in result.count
        {
            while symbol < 28 and LengthBase[symbol + 1] <= index + MinMatchLen
            {
                symbol += 1
            }

            result[index] = cast(u16, 257 + symbol)
        }

        return result
    }

    const LenExtra = #run
    {
        var result: [256] u8
        for index in result.count
        {
            result[index] = LengthExtra[LenSym[index] - 257]
        }

        return result
    }

    // Symbol and number of extra bits of a distance, less one: by value below 512, and by its high
    // bits above, where every symbol covers whole groups of 256.
    const SmallDistSym   = #run distanceSymbols!{512}(1)
    const LargeDistSym   = #run distanceSymbols!{128}(256)
    const SmallDistExtra = #run distanceExtraBits(SmallDistSym)
    const LargeDistExtra = #run distanceExtraBits(LargeDistSym)

    // Returns the symbol of each distance `1 + index * step`.
    func distanceSymbols!{Count: u32}(step: u32)->[Count] u8
    {
        var result: #returntype
        var symbol = 0_u32
        for index in Count
        {
            while symbol < 29 and DistBase[symbol + 1] <= 1 + index * step
            {
                symbol += 1
            }

            result[index] = cast(u8, symbol)
        }

        return result
    }

    func distanceExtraBits!{Count: u32}(symbols: [Count] u8)->[Count] u8
    {
        var result: #returntype
        for index in Count
        {
            result[index] = DistExtra[symbols[index]]
        }

        return result
    }

    const DefaultMaxProbes    = 48
    const NumProbes: [11] u32 = [
        0, 1, 6, 32, 16, 32, DefaultMaxProbes, 256, 512, 768, 1500]

    const MaxSupportedHuffCodeSize = 32
    const MaxHuffTables   = 3
    const MaxHuffSymbols0 = 288_u32
    const MaxHuffSymbols1 = 32_u32
    const MaxHuffSymbols2 = 19_u32
    const LzDictSize      = 32768
    const LzDictSizeMask  = LzDictSize - 1
    const MinMatchLen     = 3
    const ShortMatchLimit = 8 * 1024
    const MinBulkRunBytes = 64
    const MaxMatchLen     = 258

    const LzCodeBufSize = 24 * 1024

    // Keep the stored-mode boundary originally set by these literal records and flag bytes.
    const StoredBlockBytes = ((LzCodeBufSize - 8) * 8 + 8) / 9
    const LzHashBits       = 15

    const OutBufSize     = (LzCodeBufSize * 13) / 10
    const MaxHuffSymbols = 288
    const LzHashSize     = 1 << LzHashBits

    // The hash covers the four bytes at a position, mixed by the golden-ratio constant and
    // taken from the top of the product, where every input byte has spread.
    //
    // Three bytes is what the format's shortest match needs, and it is what miniz hashes, but
    // on filtered image data three-byte sequences repeat about twenty-six times inside one
    // window: the chain stops being a hash bucket and becomes a list of genuine duplicates the
    // search has to walk to the end. A fourth byte splits those apart. A match shorter than
    // four bytes can still be recorded when the search finds one, it is just no longer what
    // the chain is built to find, which is the same trade libdeflate and zlib-ng make.
    const LzHashMultiplier = 0x9E3779B1_u32
    const LzHashDiscard    = 32 - LzHashBits

    // Shortest-match table: one slot per three-byte sequence, no chain.
    //
    // The chain above cannot produce a three-byte match, and dropping those costs about 7% of
    // the compressed size on data whose repeats really are that short - a photograph stored as
    // raw pixels repeats a colour, not a run. One slot is enough to get them back: a match this
    // short only pays for itself at a short distance, so the most recent position is the only
    // candidate worth keeping, and it is consulted only when the chain came back empty.
    const LzHash3Multiplier = 0x2C9277B5_u32

    const GreedyParsing           = 0x04000
    const NonDeterministicParsing = 0x08000
    const RleMatches              = 0x10000
    const FilterMatches           = 0x20000
    const ForceAllStaticBlocks    = 0x40000
    const FastMatching            = 0x80000

    const HuffmanOnly   = 0
    const MaxProbesMask = 0xFFF_u32

    struct SymFreq
    {
        key:      u16     // Symbol frequency while sorting, then tree links and code lengths while building the code.
        symIndex: u16     // Symbol this entry describes.
    }

    struct Compressor
    {
        compressFlags: u32         // Probe count in the low 12 bits, plus the parsing and block flags.
        maxProbes:     [2] u32     // Probe limits before and after finding a 32-byte match.
        greedyParsing: bool        // Takes a match immediately instead of checking the next position.

        lookaheadPos:     u32     // Source position of the first byte not yet coded.
        dictSize:         u32     // Number of already coded bytes a match can reach back into.
        recordsEnd:       u32     // Index of the next free byte of 'lzCodeBuf'.
        flagIndex:        u32     // Index in 'lzCodeBuf' of the flag byte of the current group of eight records, written once the group is full.
        flags:            u32     // The flags of this group, one bit per match, from the high bit of the byte.
        outputEnd:        u32     // Index of the next free byte of 'outputBuf'.
        outputLimit:      u32     // Limit past which a block no longer fits the output buffer.
        numFlagsLeft:     u32     // Records left before the flag byte is full.
        totalLzBytes:     u32     // Input bytes covered by the pending records.
        lzCodeBufDictPos: u32     // Source position of the first byte covered by the pending records.

        bitsIn:    u32     // Number of valid bits in 'bitBuffer'.
        bitBuffer: u32     // Output bits not yet written as a whole byte.

        savedMatchDist: u32     // Distance of the match deferred by lazy parsing.
        savedMatchLen:  u32     // Length of the match deferred by lazy parsing, or zero.
        savedLit:       u32     // Literal to emit if the deferred match loses to the next one.

        // Frequencies for the literal/length, distance, and code-length tables.
        huffCount:     [MaxHuffTables, MaxHuffSymbols] u16
        huffCodes:     [MaxHuffTables, MaxHuffSymbols] u16     // Huffman code of each symbol, bit-reversed for output.
        huffCodeSizes: [MaxHuffTables, MaxHuffSymbols] u8      // Huffman code length of each symbol.

        lzCodeBuf: [LzCodeBufSize] u8     // Pending literal and match records of the current block.

        outputBuf: [OutBufSize] u8     // The block being coded, before it goes to the destination.

        // Inserted links are overwritten before each valid search. The bucket
        // heads and the final unindexed position are reset for every stream.
        next:  [LzDictSize * 2] u16     // Previous position with the same four-byte hash.
        hash:  [LzHashSize] u16         // Most recent position of each four-byte hash.
        hash3: [LzHashSize] u16         // Most recent position of each three-byte sequence.
        prev3: [LzDictSize] u16         // Position that held a three-byte sequence before this one.
    }

    #assert(Reflection.isPod(Compressor))

    // Packs the code lengths of a dynamic block: a length stands for itself, 16 repeats the previous
    // one, and 17 and 18 stand for runs of zeros. A repeat count follows each of those three.
    struct CodeLengthPacker
    {
        packed:   [MaxHuffSymbols0 + MaxHuffSymbols1] u8
        counts:   [MaxHuffSymbols2] u16     // Uses of each packed symbol, repeat counts excluded.
        count:    u32           // Number of bytes in 'packed'.
        previous: u8 = 0xFF     // Last length added.
        repeats:  u32           // Repetitions of 'previous' not packed yet.
        zeros:    u32           // Zero lengths not packed yet.
    }

    impl CodeLengthPacker
    {
        mtd add(length: u8)
        {
            if not length
            {
                .flushRepeats()
                .zeros += 1
                if .zeros == 138
                {
                    .flushZeros()
                }
            }
            else
            {
                .flushZeros()
                if length != .previous
                {
                    .flushRepeats()
                    .put(length)
                }
                else
                {
                    .repeats += 1
                    if .repeats == 6
                    {
                        .flushRepeats()
                    }
                }
            }

            .previous = length
        }

        mtd finish()
        {
            .flushRepeats()
            .flushZeros()
        }

        private mtd put(symbol: u8)
        {
            .counts[symbol] += 1
            .packed[.count] = symbol
            .count += 1
        }

        private mtd putRun(symbol: u8, extra: u32)
        {
            .put(symbol)
            .packed[.count] = cast(u8, extra)
            .count += 1
        }

        private mtd flushRepeats()
        {
            if .repeats >= 3
            {
                .putRun(16, .repeats - 3)
            }
            else
            {
                for _ in .repeats
                {
                    .put(.previous)
                }
            }

            .repeats = 0
        }

        private mtd flushZeros()
        {
            if .zeros > 10
            {
                .putRun(18, .zeros - 11)
            }
            else if .zeros >= 3
            {
                .putRun(17, .zeros - 3)
            }
            else
            {
                for _ in .zeros
                {
                    .put(0)
                }
            }

            .zeros = 0
        }
    }
}

// Compresses data into the raw Deflate format (RFC 1951).
//
// Call [[Core.Compress.Deflate.init]] before each [[Core.Compress.Deflate.compress]]; the
// compressor state is allocated once and reused by later calls. Use [[Core.Compress.ZLib]]
// for a zlib stream, which wraps Deflate data with a header and a checksum.
#[Swag.Opaque, Swag.NoCopy]
public struct Deflate
{
    // Compression state, established by 'init' and consumed by 'compress'.

    private
    {
        #[Swag.Owns]
        state:     maybe *Compressor     // Compressor state, allocated on first compressed stream.
        stored:    bool     // Writes stored blocks directly when no compression is requested.
        initFlags: CompressionFlags = CompressionFlags.Default     // Flags 'init' was given.
    }

    // Running checksum of the compressed data. The container formats built on top of Deflate
    // read it to write their own trailer.
    internal adler: Hash.Adler32
}

impl Deflate
{
    func createCompFlagsFromZipParams(level: CompressionLevel, strategy: CompressionStrategy)->u32
    {
        var compFlags = NumProbes[Math.min(10_u32, cast(u32, level))]
        if cast(u32, level) <= 3
        {
            compFlags |= GreedyParsing
        }

        switch strategy
        {
        case .Filtered:    compFlags |= FilterMatches
        case .HuffmanOnly: compFlags &= ~MaxProbesMask
        case .Fixed:       compFlags |= ForceAllStaticBlocks
        case .Rle:         compFlags |= RleMatches
        case .FastMatches: compFlags = GreedyParsing | FastMatching | NumProbes[1]
        case .Default:     break
        }

        return compFlags
    }

    mtd setup(flags: u32)
    {
        with let state = unwrap .state
        {
            .compressFlags = flags
            .maxProbes[0]  = 1 + ((flags & 0xFFF) + 2) / 3
            .greedyParsing = (flags & GreedyParsing) != 0
            .maxProbes[1]  = 1 + (((flags & 0xFFF) >> 2) + 2) / 3
            .recordsEnd    = 1
            .flagIndex     = 0
            .numFlagsLeft  = 8
        }
    }

    mtd recordLiteral(literal: u8)
    {
        let d = unwrap .state
        d.lzCodeBuf[d.recordsEnd] = literal
        d.recordsEnd              += 1
        d.totalLzBytes            += 1
        d.huffCount[0, literal]   += 1
        .endRecord(0)
    }

    mtd recordMatch(length, distance: u32)
    {
        let d         = unwrap .state
        let records   = d.lzCodeBuf[d.recordsEnd until d.recordsEnd + 3]
        let matchLen  = length - MinMatchLen
        let matchDist = distance - 1
        records[0]     = cast(u8, matchLen)
        records[1]     = Math.byteAt(matchDist, 0)
        records[2]     = Math.byteAt(matchDist, 1)
        d.recordsEnd   += 3
        d.totalLzBytes += length

        let small = SmallDistSym[matchDist & 511]
        let large = LargeDistSym[(matchDist >> 8) & 127]
        d.huffCount[1, matchDist < 512 ? small : large] += 1
        d.huffCount[0, LenSym[matchLen]] += 1
        .endRecord(0x80)
    }

    // Shifts the kind of the record just written into the current flag byte, and reserves the next
    // flag byte after each group of eight records.
    #[Swag.Inline]
    mtd endRecord(flag: u32)
    {
        let d = unwrap .state
        d.flags        = (d.flags >> 1) | flag
        d.numFlagsLeft -= 1
        if d.numFlagsLeft == 0
        {
            d.lzCodeBuf[d.flagIndex] = cast(u8, d.flags)
            d.numFlagsLeft = 8
            d.flagIndex    = d.recordsEnd
            d.recordsEnd   += 1
        }
    }

    // Fifteen consecutive chain entries can be checked together once their links are
    // known to be contiguous. The caller charges five groups of three probes.
    //
    // `source` ends where the next match can, and `length` is less than its part after `origin`.
    #[Swag.Inline]
    mtd canSkipConsecutiveProbes(source: [..] const u8, pos, origin, maxDist, length: u32, boundary: u16)->bool
    {
        if pos < 16
        {
            return false
        }

        let d    = unwrap .state
        let next = d.next[pos]
        if next < 16 or (next & LzDictSizeMask) != pos - 1
        {
            return false
        }

        let distance = cast(u16, (origin - (next - 14)))
        if distance <= 14 or distance > maxDist
        {
            return false
        }

        const Offsets = cast(Simd.U16x8, [0_u16, 1, 2, 3, 4, 5, 6, 7])
        var nearer, farther: Simd.U16x8
        #[Swag.Trusted("'pos' is at least 16 and is the index of a link above, so the sixteen links that end there are in the array")]
        {
            nearer  = Simd.load(ref d.next[pos - 7])
            farther = Simd.load(ref d.next[pos - 15])
        }

        if not Simd.allTrue(nearer == Simd.splat(cast(u16, (next - 7))) + Offsets) or
           not Simd.allTrue(farther == Simd.splat(cast(u16, (next - 15))) + Offsets)
        {
            return false
        }

        // The sixteen-byte loads include one leading byte before the first candidate.
        let oldest     = origin - distance + length
        let ending     = Slice.loadAt!{Simd.U8x16}(source, oldest - 1)
        let before     = Slice.loadAt!{Simd.U8x16}(source, oldest - 2)
        let pair       = Math.littleEndianToNative(boundary)
        let last       = cast(u8, pair & 255)
        let nextBeyond = cast(u8, pair >> 8)
        let matches    = (ending == Simd.splat(nextBeyond)) & (before == Simd.splat(last))
        return (Simd.bitmask(matches) & 0xFFFE) == 0
    }

    mtd findMatch!{DETECT_RUNS: bool}(source: [..] const u8, laPos, maxDist, maxMatchLen: u32, matchDistAddr, matchLenAddr: *u32)
    {
        let d = unwrap .state

        var matchLen = deref matchLenAddr
        if not matchLen or maxMatchLen <= matchLen
        {
            return
        }

        var probePos = laPos & LzDictSizeMask
        #static if not DETECT_RUNS
        {
            // The final three-byte position has no four-byte link. The previous
            // half of the table holds the link its old window slot would have kept.
            let position = maxMatchLen >= 4 ? laPos : laPos - LzDictSize
            probePos = cast(u16, position)
        }

        // A saved match can use the shorter lazy search once a full history window is available.
        let goodMatch     = matchLen >= 32 or (matchLen >= 6 and laPos >= LzDictSize)
        var numProbesLeft = d.maxProbes[goodMatch ? 1 : 0]

        // The candidates start in the first 'maxDist' bytes of this window, and the current position follows them.
        let window = source[laPos - maxDist until laPos + maxMatchLen]

        // An improving match must include both bytes at the current boundary.
        var boundaryAt = maxDist + matchLen - 1
        var boundary   = Slice.loadAt!{u16}(window, boundaryAt)

        for
        {
            var nextProbePos: u32
            var dist:         u16

            for
            {
                numProbesLeft -= 1
                if numProbesLeft == 0
                {
                    return
                }

                #[Swag.Mixin, Swag.CalleeReturn]
                func probe()
                {
                    nextProbePos = d.next[cast(u16, probePos)]
                    if not nextProbePos
                    {
                        return
                    }

                    dist = cast(u16, (laPos - nextProbePos))
                    if dist > maxDist
                    {
                        return
                    }

                    probePos = DETECT_RUNS ? nextProbePos & LzDictSizeMask : nextProbePos
                    #[Swag.Trusted("'dist' is at most 'maxDist', the length of the match is not zero, and the load of the boundary read the two bytes 'dist' later")]
                    {
                        if cast([*] const u16, window.buffer + boundaryAt - dist)[0] == boundary
                        {
                            break
                        }
                    }
                }

                probe()
                probe()
                probe()

                // A candidate accepted above bypasses the batch check. Long
                // chains of failures can advance several groups at once.
                while DETECT_RUNS and
                      numProbesLeft > 5 and
                      .canSkipConsecutiveProbes(source, probePos, laPos, maxDist, matchLen, boundary)
                {
                    probePos      -= 15
                    numProbesLeft -= 5
                }
            }

            if not dist
            {
                break
            }

            let probeLen = commonPrefixLength(window, maxDist, maxDist - dist, 0, maxMatchLen)
            if probeLen > matchLen
            {
                deref matchDistAddr = dist
                deref matchLenAddr  = probeLen
                matchLen = probeLen
                if matchLen == maxMatchLen
                {
                    return
                }

                boundaryAt = maxDist + matchLen - 1
                boundary   = Slice.loadAt!{u16}(window, boundaryAt)
            }
        }
    }

    // Recovers a three-byte match, which the four-byte chain cannot hold.
    //
    // One candidate and one comparison: 'prev3' already names the position that held this
    // sequence before the current one, so there is nothing to walk. It runs only where the
    // chain came back with nothing, which is exactly where three bytes are worth the pair of
    // codes they cost. The caller guarantees three bytes remain at the current position.
    mtd findShortMatch(source: [..] const u8, origin, history: u32, matchDistAddr, matchLenAddr: *u32)
    {
        let d    = unwrap .state
        let head = cast(u32, d.prev3[origin & LzDictSizeMask])
        if not head
        {
            return
        }

        let dist = cast(u16, (origin - head))
        if not dist or dist > history or dist >= ShortMatchLimit
        {
            return
        }

        let current   = source[origin until origin + MinMatchLen]
        let candidate = source[origin - dist until origin - dist + MinMatchLen]
        if candidate[0] != current[0] or candidate[1] != current[1] or candidate[2] != current[2]
        {
            return
        }

        deref matchDistAddr = dist
        deref matchLenAddr  = MinMatchLen
    }

    mtd putBits(bits, bitCount: u32)
    {
        let d = unwrap .state

        d.bitBuffer |= (bits << d.bitsIn)
        d.bitsIn    += bitCount
        while d.bitsIn >= 8
        {
            if d.outputEnd < d.outputLimit
            {
                d.outputBuf[d.outputEnd] = cast(u8, d.bitBuffer)
                d.outputEnd += 1
            }

            d.bitBuffer >>= 8
            d.bitsIn    -= 8
        }
    }

    // Sorts the symbols of `sym0` by frequency, with `sym1` of the same size as scratch, and returns the one that has the result.
    func radixSortSyms(sym0, sym1: [..] SymFreq)->[..] SymFreq
        where result from sym0 or sym1
    {
        let numSyms = cast(u32, sym0.count)
        var hist: [256 * 2] u32
        for i in numSyms
        {
            let freq = sym0[i].key
            hist[freq & 0xFF] += 1
            hist[256 + ((freq >> 8) & 0xFF)] += 1
        }

        var totalPasses = 2
        while (totalPasses > 1) and (numSyms == hist[(totalPasses - 1) * 256])
        {
            totalPasses -= 1
        }

        var curSym    = sym0
        var newSym    = sym1
        var passShift = 0_u16
        for pass in totalPasses
        {
            let counts = hist[pass << 8 until (pass + 1) << 8]
            var curOfs = 0

            var offsets: [256] u32
            for i in 256
            {
                offsets[i] = curOfs
                curOfs     += counts[i]
            }

            for i in numSyms
            {
                let offset = ref offsets[(curSym[i].key >> passShift) & 0xFF]
                newSym[deref offset] = curSym[i]
                deref offset         += 1
            }

            swap(ref curSym, ref newSym)
            passShift += 8_u16
        }

        return curSym
    }

    func calculateMinimumRedundancy(symFreq: [..] SymFreq)
    {
        let n = cast(u32, symFreq.count)
        if n == 0
        {
            return
        }

        if n == 1
        {
            symFreq[0].key = 1
            return
        }

        // Combine the lowest weights, replacing consumed roots with parent links.
        symFreq[0].key += symFreq[1].key
        var root = 0
        var leaf = 2
        for var next = 1; next < n - 1; next += 1
        {
            if leaf >= n or symFreq[root].key < symFreq[leaf].key
            {
                symFreq[next].key = symFreq[root].key
                symFreq[root].key = cast(u16, next)
                root += 1
            }
            else
            {
                symFreq[next].key = symFreq[leaf].key
                leaf += 1
            }

            if leaf >= n or (root < next and symFreq[root].key < symFreq[leaf].key)
            {
                symFreq[next].key = cast(u16, (symFreq[next].key + symFreq[root].key))
                symFreq[root].key = cast(u16, next)
                root += 1
            }
            else
            {
                symFreq[next].key = cast(u16, (symFreq[next].key + symFreq[leaf].key))
                leaf += 1
            }
        }

        // Translate parent links into internal-node depths.
        symFreq[n - 2].key = 0
        for var next = n - 3; cast(s32, next) >= 0; next -= 1
        {
            symFreq[next].key = cast(u16, (symFreq[symFreq[next].key].key + 1))
        }

        // Assign the available leaves at each depth their final code length.
        var available = 1
        var used      = 0
        var depth     = 0
        root = n - 2
        var next = n - 1
        while available > 0
        {
            while root >= 0 and cast(s32, symFreq[root].key) == depth
            {
                used += 1
                root -= 1
            }

            while available > used
            {
                symFreq[next].key = cast(u16, depth)
                next              -= 1
                available         -= 1
            }

            available = 2 * used
            depth     += 1
            used      = 0
        }
    }

    func huffmanEnforceMaxCodeSize(numCodes: [..] s32, codeListLen, maxCodeSize: u32)
    {
        if codeListLen <= 1
        {
            return
        }

        for var i = maxCodeSize + 1; i <= MaxSupportedHuffCodeSize; i += 1
        {
            numCodes[maxCodeSize] += numCodes[i]
        }

        var total = 0_u32
        for var i = cast(s32, maxCodeSize); i > 0; i -= 1
        {
            total += (cast(u32, numCodes[i]) << (maxCodeSize - i))
        }

        while total != (1_u32 << maxCodeSize)
        {
            numCodes[maxCodeSize] -= 1
            for var i = cast(s32, maxCodeSize) - 1; i > 0; i -= 1
            {
                if numCodes[i]
                {
                    numCodes[i]     -= 1
                    numCodes[i + 1] += 2
                    break
                }
            }

            total -= 1
        }
    }

    mtd optimizeHuffmanTable(tableNum, tableLen, codeSizeLimit: u32, staticTable: bool)
    {
        let d = unwrap .state

        var numCodes: [1 + MaxSupportedHuffCodeSize] s32
        var nextCode: [MaxSupportedHuffCodeSize + 1] u32

        if staticTable
        {
            for i in tableLen
            {
                numCodes[d.huffCodeSizes[tableNum, i]] += 1
            }
        }
        else
        {
            var syms0: [MaxHuffSymbols] SymFreq
            var syms1: [MaxHuffSymbols] SymFreq

            var numUsedSyms = 0_u32
            for i in tableLen where d.huffCount[tableNum, i]
            {
                syms0[numUsedSyms].key      = cast(u16, d.huffCount[tableNum, i])
                syms0[numUsedSyms].symIndex = cast(u16, i)
                numUsedSyms += 1
            }

            let syms = radixSortSyms(syms0[until numUsedSyms], syms1[until numUsedSyms])
            calculateMinimumRedundancy(syms)

            for i in numUsedSyms
            {
                numCodes[syms[i].key] += 1
            }

            huffmanEnforceMaxCodeSize(numCodes, numUsedSyms, codeSizeLimit)

            Slice.clear(d.huffCodeSizes[tableNum][0 until])
            Slice.clear(d.huffCodes[tableNum][0 until])

            var j = numUsedSyms
            for var i = 1; i <= codeSizeLimit; i += 1
            {
                for var l = numCodes[i]; l > 0; l -= 1
                {
                    j -= 1
                    d.huffCodeSizes[tableNum, syms[j].symIndex] = cast(u8, i)
                }
            }
        }

        nextCode[1] = 0
        var j = 0
        for var i = 2; i <= codeSizeLimit; i += 1
        {
            j = (j + numCodes[i - 1]) << 1
            nextCode[i] = j
        }

        for i in tableLen where d.huffCodeSizes[tableNum, i]
        {
            let codeSize = d.huffCodeSizes[tableNum, i]
            d.huffCodes[tableNum, i] = reverse16(cast(u16, nextCode[codeSize]), codeSize)
            nextCode[codeSize]       += 1
        }
    }

    mtd startStaticBlock()
    {
        let d = unwrap .state

        Slice.copy(d.huffCodeSizes[0][until FixedLength.count], FixedLength)
        Slice.copy(d.huffCodeSizes[1][until FixedDist.count], FixedDist)
        .optimizeHuffmanTable(0, 288, 15, true)
        .optimizeHuffmanTable(1, 32, 15, true)

        .putBits(1, 2)
    }

    mtd startDynamicBlock()
    {
        let d = unwrap .state
        d.huffCount[0, 256] = 1
        .optimizeHuffmanTable(0, MaxHuffSymbols0, 15, false)
        .optimizeHuffmanTable(1, MaxHuffSymbols1, 15, false)

        // The lengths of both codes form a single sequence.
        let numLitCodes  = usedSymbolCount(d.huffCodeSizes[0], 257, 286)
        let numDistCodes = usedSymbolCount(d.huffCodeSizes[1], 1, 30)
        var packer: CodeLengthPacker
        for symbol in numLitCodes
        {
            packer.add(d.huffCodeSizes[0, symbol])
        }

        for symbol in numDistCodes
        {
            packer.add(d.huffCodeSizes[1, symbol])
        }

        packer.finish()
        Slice.copy(d.huffCount[2][until packer.counts.count], packer.counts)
        .optimizeHuffmanTable(2, MaxHuffSymbols2, 7, false)

        var numBitLengths = MaxHuffSymbols2
        while numBitLengths > 4 and not d.huffCodeSizes[2, CodeLengthOrder[numBitLengths - 1]]
        {
            numBitLengths -= 1
        }

        .putBits(2, 2)
        .putBits(numLitCodes - 257, 5)
        .putBits(numDistCodes - 1, 5)
        .putBits(numBitLengths - 4, 4)
        for i in numBitLengths
        {
            .putBits(cast(u32, d.huffCodeSizes[2, CodeLengthOrder[i]]), 3)
        }

        var next = 0_u32
        while next < packer.count
        {
            let symbol = packer.packed[next]
            next += 1
            .putBits(cast(u32, d.huffCodes[2, symbol]), cast(u32, d.huffCodeSizes[2, symbol]))
            if symbol >= 16
            {
                .putBits(cast(u32, packer.packed[next]), RepeatExtraBits[symbol - 16])
                next += 1
            }
        }
    }

    // Returns one more than the last symbol with a code, or `minimum` when that is larger.
    func usedSymbolCount(codeSizes: [..] const u8, minimum, maximum: u32)->u32
    {
        var count = maximum
        while count > minimum and not codeSizes[count - 1]
        {
            count -= 1
        }

        return count
    }

    mtd compressLzCodes()->bool
    {
        let d           = unwrap .state
        var output      = d.outputEnd
        let limit       = d.outputLimit
        var pending     = cast(u64, d.bitBuffer)
        var pendingBits = d.bitsIn

        #[Swag.Mixin]
        func drainBytes()
        {
            let count = pendingBits >> 3
            if count and output < limit
            {
                // The block buffer has sixteen bytes past this logical limit.
                Slice.storeAt(d.outputBuf, output, Math.littleEndianToNative(pending))
                output += Math.min(limit - output, count)
            }

            pending     >>= count * 8
            pendingBits &= 7
        }

        #[Swag.Mixin]
        func append(bits: u64, count: u32)
        {
            if pendingBits + count >= 64
            {
                drainBytes()
            }

            pending     |= bits << pendingBits
            pendingBits += count
        }

        let recordsEnd = d.recordsEnd
        var flags      = 1_u32
        for var next = 0_u32; next < recordsEnd; flags >>= 1
        {
            if flags == 1
            {
                flags = cast(u32, d.lzCodeBuf[next]) | 0x100
                next  += 1
            }

            // The buffer has room for these four bytes after any record.
            let record = Math.littleEndianToNative(Slice.loadAt!{u32}(d.lzCodeBuf, next))
            if flags & 1
            {
                let matchLen  = record & 0xFF
                let matchDist = (record >> 8) & 0xFFFF
                next += 3

                let lenSymbol = LenSym[matchLen]
                let lenBits   = cast(u32, d.huffCodeSizes[0, lenSymbol])
                let lenExtra  = cast(u32, LenExtra[matchLen])

                var distSymbol, distExtra: u32
                if matchDist < 512
                {
                    distSymbol = SmallDistSym[matchDist]
                    distExtra  = SmallDistExtra[matchDist]
                }
                else
                {
                    distSymbol = LargeDistSym[matchDist >> 8]
                    distExtra  = LargeDistExtra[matchDist >> 8]
                }

                let distBits  = cast(u32, d.huffCodeSizes[1, distSymbol])
                let distStart = lenBits + lenExtra
                let packed    = cast(u64, d.huffCodes[0, lenSymbol]) |
                                (cast(u64, matchLen & ((1_u32 << lenExtra) - 1)) << lenBits) |
                                (cast(u64, d.huffCodes[1, distSymbol]) << distStart) |
                                (cast(u64, matchDist & ((1_u32 << distExtra) - 1)) << (distStart + distBits))
                append(packed, distStart + distBits + distExtra)
            }
            else
            {
                let literal = record & 0xFF
                next += 1
                append(cast(u64, d.huffCodes[0, literal]), cast(u32, d.huffCodeSizes[0, literal]))
            }
        }

        append(cast(u64, d.huffCodes[0, 256]), cast(u32, d.huffCodeSizes[0, 256]))
        drainBytes()
        d.outputEnd = output
        d.bitBuffer = cast(u32, pending)
        d.bitsIn    = pendingBits
        return output < limit
    }

    mtd compressBlock(staticBlock: bool)->bool
    {
        if staticBlock
        {
            .startStaticBlock()
        }
        else
        {
            .startDynamicBlock()
        }

        return .compressLzCodes()
    }

    // Pads the output with zero bits up to the next byte boundary.
    mtd alignBits()
    {
        let pending = (unwrap .state).bitsIn
        if pending
        {
            .putBits(0, 8 - pending)
        }
    }

    // Starts a stored block of `size` bytes, past its final-block bit.
    mtd putStoredHeader(size: u32)
    {
        .putBits(0, 2)
        .alignBits()
        .putBits(size & 0xFFFF, 16)
        .putBits(~size & 0xFFFF, 16)
    }

    // Codes the pending records as one block, or stores the bytes they cover when that is smaller,
    // and appends it to `result`.
    mtd flushBlock(result: *Array!{u8}, source: [..] const u8, finish: bool, continued = false)
        where ends result
    {
        let d = unwrap .state

        // The aligned continuation can need two bytes for its header plus LEN/NLEN.
        const ContinuationBytes = 6
        d.outputEnd   = 0
        d.outputLimit = OutBufSize - 16 - (continued ? ContinuationBytes : 0)

        // Complete the last flag byte, or drop it when no record uses it.
        d.lzCodeBuf[d.flagIndex] = cast(u8, d.flags >> d.numFlagsLeft)
        d.recordsEnd -= d.numFlagsLeft == 8 ? 1 : 0

        .putBits(finish and not continued ? 1 : 0, 1)
        let blockStart = d.outputEnd
        let savedBits  = d.bitBuffer
        let savedCount = d.bitsIn

        #[Swag.Mixin]
        func rewind()
        {
            d.outputEnd = blockStart
            d.bitBuffer = savedBits
            d.bitsIn    = savedCount
        }

        let fits = .compressBlock((d.compressFlags & ForceAllStaticBlocks) or (d.totalLzBytes < 48))
        if d.totalLzBytes and
           (d.outputEnd - blockStart + 1) >= d.totalLzBytes and
           (d.lookaheadPos - d.lzCodeBufDictPos) <= d.dictSize
        {
            rewind()
            .putStoredHeader(d.totalLzBytes)

            // Stored bytes are already aligned. The logical limit also applies
            // to the direct copy, just as it does to each call to putBits.
            let count = Math.min(d.totalLzBytes, d.outputLimit - d.outputEnd)
            let from  = d.lzCodeBufDictPos
            Slice.copy(d.outputBuf[d.outputEnd until d.outputEnd + count], source[from until from + count])
            d.outputEnd += count
        }
        else if not fits
        {
            rewind()
            discard .compressBlock(true)
        }

        if continued
        {
            // An empty stored block ends this fragment on a byte boundary.
            d.outputLimit += ContinuationBytes
            .putBits(0, 1)
            .putStoredHeader(0)
        }
        else if finish
        {
            .alignBits()
        }

        Slice.clear(d.huffCount[0][until MaxHuffSymbols0])
        Slice.clear(d.huffCount[1][until MaxHuffSymbols1])
        d.recordsEnd       = 1
        d.flagIndex        = 0
        d.numFlagsLeft     = 8
        d.lzCodeBufDictPos += d.totalLzBytes
        d.totalLzBytes     = 0

        result.add(d.outputBuf[until d.outputEnd])
    }

    mtd const shouldFlushBlock()->bool
    {
        let d = unwrap .state
        if d.recordsEnd > LzCodeBufSize - 8
        {
            return true
        }

        if d.totalLzBytes <= 31 * 1024
        {
            return false
        }

        // Flush a large block when its records no longer promise useful compression.
        let estimatedBytes = (d.recordsEnd * 115) >> 7
        return estimatedBytes >= d.totalLzBytes
    }

    mtd writeStoredBlocks(result: *Array!{u8}, source: [..] const u8, continued: bool)
        where ends result
    {
        const HeaderBytes = 5
        let blockCount = source.count / StoredBlockBytes + 1
        result.reserve(result.count + source.count + blockCount * HeaderBytes)
        var offset = 0_u64
        for
        {
            let remaining = source.count - offset
            let final     = remaining < StoredBlockBytes
            let bytes     = Math.min(remaining, cast(u64, StoredBlockBytes))
            var header: [HeaderBytes] u8
            header[0] = final and not continued ? 1 : 0
            header[1] = cast(u8, (bytes & 255))
            header[2] = cast(u8, (bytes >> 8))
            header[3] = ~header[1]
            header[4] = ~header[2]
            result.add(header)
            result.add(source[offset until offset + bytes])
            offset += bytes
            if final
            {
                break
            }
        }
    }

    // Sample the input before selecting the loop that detects uniform runs.
    // Both loops maintain the same history and produce the same stream.
    func hasRepeatedRuns(source: [..] const u8)->bool
    {
        const SampleBytes = 4096
        if source.count < SampleBytes
        {
            return false
        }

        let start   = (source.count - SampleBytes) / 2
        let sample  = source[start until start + SampleBytes]
        var matches = 0
        for index in SampleBytes / MinBulkRunBytes
        {
            let block = sample[index * MinBulkRunBytes until (index + 1) * MinBulkRunBytes]
            if Deflate.allBytesMatch(block, block[0])
            {
                matches += 1
                if matches == 4
                {
                    return true
                }
            }
        }

        return false
    }

    #[Swag.NoInline]
    func allBytesMatch(source: [..] const u8, value: u8)->bool
    {
        let count   = source.count
        let pattern = Simd.splat(value)
        var offset  = 0_u64
        while count - offset >= 16
        {
            if Simd.anyTrue(Slice.loadAt!{Simd.U8x16}(source, offset) != pattern)
            {
                return false
            }

            offset += 16
        }

        for index in offset until count where source[index] != value
        {
            return false
        }

        return true
    }

    #[Swag.NoInline]
    mtd linkRepeatedWindows(insPos, count: u32, value: u8)
    {
        let d = unwrap .state

        // Each window contains the same bytes and extends both hash chains.
        let window = cast(u32, value) * 0x01010101
        let hash   = windowHash(window)
        let hash3  = shortHash(window)
        let first  = insPos & LzDictSizeMask
        d.next[first]  = d.hash[hash]
        d.prev3[first] = d.hash3[hash3]
        const Sequence = cast(Simd.U16x8, [0_u16, 1, 2, 3, 4, 5, 6, 7])
        var index = 1_u32
        while count - index >= 8
        {
            let pos = (insPos + index) & LzDictSizeMask
            if LzDictSize - pos < 8
            {
                break
            }

            let previous = Simd.splat(cast(u16, (insPos + index - 1))) + Sequence
            Slice.storeAt(d.next, pos, previous)
            Slice.storeAt(d.prev3, pos, previous)
            index += 8
        }

        for offset in index until count
        {
            let pos      = (insPos + offset) & LzDictSizeMask
            let previous = cast(u16, (insPos + offset - 1))
            d.next[pos]  = previous
            d.prev3[pos] = previous
        }

        let last = cast(u16, (insPos + count - 1))
        d.hash[hash]   = last
        d.hash3[hash3] = last
    }

    // Returns the slot of the four bytes of `window`, the first one highest.
    #[Swag.Inline]
    func windowHash(window: u32)->u32 => (window * LzHashMultiplier) >> LzHashDiscard

    // Returns the slot of the first three bytes of `window`.
    #[Swag.Inline]
    func shortHash(window: u32)->u32 => ((window >> 8) * LzHash3Multiplier) >> LzHashDiscard

    mtd prepareMatchIndex(source: [..] const u8)
    {
        let d = unwrap .state
        if source.count <= 2048
        {
            // Small streams only visit buckets named by their four-byte windows.
            for offset in Math.max(source.count, 3_u64) - 3
            {
                let window = Math.bigEndianToNative(Slice.loadAt!{u32}(source, offset))
                d.hash[windowHash(window)] = 0
                d.hash3[shortHash(window)] = 0
            }
        }
        else
        {
            Slice.clear(d.hash)
            Slice.clear(d.hash3)
        }

        if source.count >= 3 and source.count - 3 < LzDictSize
        {
            // The final three-byte position has no window or prior ring entry.
            let tail = source.count - 3
            d.next[tail]  = 0
            d.next[tail + LzDictSize] = 0
            d.prev3[tail] = 0
        }
    }

    mtd compressLiterals(result: *Array!{u8}, source: [..] const u8)
        where ends result
    {
        let d      = unwrap .state
        let size   = cast(u32, source.count)
        var origin = 0_u32
        while origin < size
        {
            let count   = Math.min(size - origin, cast(u32, StoredBlockBytes))
            let current = source[origin until origin + count]
            let groups  = count >> 3
            let tail    = count & 7
            var target  = 0_u32
            for byte in current
            {
                d.huffCount[0, byte] += 1
            }

            // Each group starts with a zero flag byte and holds eight literal bytes.
            for index in groups
            {
                let word = Slice.loadAt!{u64}(current, index * 8)
                d.lzCodeBuf[target] = 0
                Slice.storeAt(d.lzCodeBuf, target + 1, word)
                target += 9
            }

            d.lzCodeBuf[target] = 0
            Slice.copy(d.lzCodeBuf[target + 1 until target + 1 + tail], current[groups * 8 to])
            d.recordsEnd   = target + 1 + tail
            d.flagIndex    = target
            d.flags        = 0
            d.numFlagsLeft = 8 - tail
            d.totalLzBytes = count
            origin         += count
            if count == StoredBlockBytes
            {
                let lookahead = Math.min(size - (origin - 1), cast(u32, MaxMatchLen))
                d.lookaheadPos = origin
                d.dictSize     = Math.min(origin - 1, LzDictSize - lookahead) + 1
                .flushBlock(result, source, finish: false)
            }
        }
    }

    // Distance-one parsing needs no match index.
    mtd compressRuns(result: *Array!{u8}, source: [..] const u8)
        where ends result
    {
        let d      = unwrap .state
        let size   = cast(u32, source.count)
        var origin = 0_u32
        while origin < size
        {
            let lookahead = Math.min(size - origin, cast(u32, MaxMatchLen))
            var run       = 0_u32
            if origin and (origin & LzDictSizeMask) != 1 and lookahead >= MinMatchLen
            {
                let current = source[origin until origin + lookahead]
                let pattern = Slice.loadAt!{u32}(source, origin - 1)
                if pattern == (pattern & 255) * 0x01010101
                {
                    let value    = cast(u8, (pattern & 255))
                    let repeated = Simd.splat(value)
                    run = MinMatchLen
                    while lookahead - run >= 16
                    {
                        let mask = Simd.bitmask(Slice.loadAt!{Simd.U8x16}(current, run) == repeated)
                        if mask != 0xFFFF
                        {
                            run += Math.trailingZeros((~mask) & 0xFFFF)
                            break
                        }

                        run += 16
                    }

                    while run < lookahead and current[run] == value
                    {
                        run += 1
                    }
                }
            }

            var length = 1_u32
            if run >= MinMatchLen
            {
                .recordMatch(run, 1)
                length = run
            }
            else
            {
                .recordLiteral(source[origin])
            }

            origin += length
            if .shouldFlushBlock()
            {
                d.lookaheadPos = origin
                d.dictSize     = Math.min(origin - length, LzDictSize - lookahead) + length
                .flushBlock(result, source, finish: false)
            }
        }
    }

    // Returns how many of the first `limit` bytes from `current` equal the ones from `previous`, given that the first `known` are.
    #[Swag.Inline]
    func commonPrefixLength(source: [..] const u8, current, previous, known, limit: u32)->u32
    {
        let first  = source[current until current + limit]
        let second = source[previous until previous + limit]
        var length = known
        while limit - length >= #sizeof(Simd.U8x16)
        {
            var equal: u32
            #[Swag.Trusted("The two slices have 'limit' bytes, and sixteen of them are left at 'length'")]
            {
                equal = Simd.bitmask(Simd.load(first.buffer + length) == Simd.load(second.buffer + length))
            }

            if equal != 0xFFFF
            {
                return length + Math.trailingZeros((~equal) & 0xFFFF)
            }

            length += #sizeof(Simd.U8x16)
        }

        while length < limit and first[length] == second[length]
        {
            length += 1
        }

        return length
    }

    mtd compressFastMatches!{Tagged: bool}(result: *Array!{u8}, source: [..] const u8)
        where ends result
    {
        let d         = unwrap .state
        let inputSize = cast(u32, source.count)

        // Reuse the chain storage for the two recent positions, which are read together, and any hash tags.
        const TagBits = 8_u32
        const TagMask = (1_u32 << TagBits) - 1
        #assert(LzHashSize * #sizeof(u32) <= LzDictSize * 2 * #sizeof(u16))
        Slice.clear(d.next[until LzHashSize * 2])
        #static if Tagged
        {
            Slice.clear(d.hash)
        }

        Slice.clear(d.hash3)
        var origin = 0_u32
        while origin < inputSize
        {
            let lookahead       = Math.min(inputSize - origin, cast(u32, MaxMatchLen))
            let history         = Math.min(origin, LzDictSize - lookahead)
            var length          = 1_u32
            var matchedDistance = 0_u32
            if lookahead >= 4
            {
                let word   = Slice.loadAt!{u32}(source, origin)
                let window = Math.bigEndianToNative(word)
                let mixed  = window * LzHashMultiplier
                let key    = mixed >> LzHashDiscard
                let tag    = (mixed >> (LzHashDiscard - TagBits)) & TagMask
                let key3   = shortHash(window)
                var heads  = Slice.loadAt!{u32}(d.next, key * 2)
                var tags   = Tagged ? cast(u32, d.hash[key]) : 0_u32
                let head3  = d.hash3[key3]
                Slice.storeAt(d.next, key * 2, (heads << 16) | cast(u32, cast(u16, origin)))
                #static if Tagged
                {
                    d.hash[key] = cast #wrap (u16, (tags << TagBits) | tag)
                }

                d.hash3[key3] = cast(u16, origin)

                // A tag rules out a collision without reading the candidate bytes.
                // Always check the distance and bytes, including after a position wrap.
                for _ in 2
                {
                    let head         = cast(u16, heads & 0xFFFF)
                    let candidateTag = tags & TagMask
                    let distance     = cast(u32, cast(u16, (origin - head)))
                    heads >>= 16
                    tags  >>= TagBits
                    if (not Tagged or candidateTag == tag) and
                       head and
                       distance and
                       distance <= history
                    {
                        if Slice.loadAt!{u32}(source, origin - distance) == word
                        {
                            let count = commonPrefixLength(source, origin, origin - distance, 4, lookahead)
                            if count > length
                            {
                                length = count
                                matchedDistance = distance
                                if length >= 16
                                {
                                    break
                                }
                            }
                        }
                    }
                }

                if not matchedDistance
                {
                    let shortDistance = cast(u32, cast(u16, (origin - head3)))
                    if head3 and
                       shortDistance and
                       shortDistance <= history and
                       shortDistance < ShortMatchLimit
                    {
                        let candidate  = origin - shortDistance
                        let difference = Math.bigEndianToNative(Slice.loadAt!{u32}(source, candidate)) ^ window
                        if (difference >> 8) == 0
                        {
                            length = difference ? 3 : commonPrefixLength(source, origin, candidate, 4, lookahead)
                            matchedDistance = shortDistance
                        }
                    }
                }
            }

            if matchedDistance
            {
                .recordMatch(length, matchedDistance)
            }
            else
            {
                .recordLiteral(source[origin])
            }

            origin += length
            if .shouldFlushBlock()
            {
                d.lookaheadPos = origin
                d.dictSize     = history + length
                .flushBlock(result, source, finish: false)
            }
        }
    }

    // Keeps a match until the next position shows whether a longer one starts there.
    #[Swag.Inline]
    mtd deferMatch(literal: u8, length, distance: u32)
    {
        let d = unwrap .state
        d.savedLit       = literal
        d.savedMatchLen  = length
        d.savedMatchDist = distance
    }

    mtd compress!{DETECT_RUNS: bool}(result: *Array!{u8}, source: [..] const u8)
        where ends result
    {
        let d         = unwrap .state
        let inputSize = cast(u32, source.count)
        var origin:   u32
        var position: u32

        while origin < inputSize
        {
            // Add a position to the chains as soon as its four-byte window enters lookahead.
            let lookahead = Math.min(inputSize - origin, cast(u32, MaxMatchLen))
            let history   = Math.min(origin, LzDictSize - lookahead)
            let limit     = Math.max(origin + lookahead, 3_u32) - 3
            if DETECT_RUNS and
               limit - position >= MinBulkRunBytes and
               Deflate.allBytesMatch(source[position until limit + 3], source[position])
            {
                .linkRepeatedWindows(position, limit - position, source[position])
                position = limit
            }

            while position < limit
            {
                let window = Math.bigEndianToNative(Slice.loadAt!{u32}(source, position))
                let hash   = windowHash(window)
                let hash3  = shortHash(window)
                let slot   = position & LzDictSizeMask

                // The scalar search follows full 16-bit positions directly. The
                // repeated-run search keeps the narrower ring used by its SIMD batches.
                let linkSlot = DETECT_RUNS ? slot : cast(u32, cast(u16, position))
                d.next[linkSlot] = d.hash[hash]
                d.prev3[slot]    = d.hash3[hash3]
                d.hash[hash]     = cast(u16, position)
                d.hash3[hash3]   = cast(u16, position)
                position         += 1
            }

            // Find a match at the current position.
            var lenToMove    = 1_u32
            var curMatchDist = 0_u32
            var curMatchLen  = d.savedMatchLen ? d.savedMatchLen : cast(u32, (MinMatchLen - 1))

            let curPos = origin & LzDictSizeMask
            .findMatch!{DETECT_RUNS}(source, origin, history, lookahead, ref curMatchDist, ref curMatchLen)
            if not curMatchDist and history and lookahead >= MinMatchLen
            {
                .findShortMatch(source, origin, history, ref curMatchDist, ref curMatchLen)
            }

            if ((curMatchLen == MinMatchLen) and (curMatchDist >= ShortMatchLimit)) or
               (curPos == curMatchDist) or
               ((d.compressFlags & FilterMatches) and (curMatchLen <= 5))
            {
                curMatchDist, curMatchLen = 0
            }

            // Resolve a deferred match before committing this position.
            if d.savedMatchLen
            {
                if curMatchLen > d.savedMatchLen
                {
                    .recordLiteral(cast(u8, d.savedLit))
                    if curMatchLen >= 128
                    {
                        .recordMatch(curMatchLen, curMatchDist)
                        d.savedMatchLen = 0
                        lenToMove       = curMatchLen
                    }
                    else
                    {
                        .deferMatch(source[origin], curMatchLen, curMatchDist)
                    }
                }
                else
                {
                    .recordMatch(d.savedMatchLen, d.savedMatchDist)
                    lenToMove       = d.savedMatchLen - 1
                    d.savedMatchLen = 0
                }
            }
            else if not curMatchDist
            {
                .recordLiteral(source[origin])
            }
            else if d.greedyParsing or (curMatchLen >= 128)
            {
                .recordMatch(curMatchLen, curMatchDist)
                lenToMove = curMatchLen
            }
            else
            {
                .deferMatch(source[origin], curMatchLen, curMatchDist)
            }

            Swag.assert(lookahead >= lenToMove)
            origin += lenToMove
            if .shouldFlushBlock()
            {
                d.lookaheadPos = origin
                d.dictSize     = history + lenToMove
                .flushBlock(result, source, finish: false)
            }
        }
    }

    // Codes `source` with the match search that suits its contents.
    mtd compressMatches(result: *Array!{u8}, source: [..] const u8)
        where ends result
    {
        let fast     = ((unwrap .state).compressFlags & FastMatching) != 0
        let repeated = hasRepeatedRuns(source)
        if fast and source.count >= 2048 and not repeated
        {
            // Clearing the tags costs more than it saves on small inputs.
            if source.count >= 64 * 1024
            {
                .compressFastMatches!{true}(result, source)
            }
            else
            {
                .compressFastMatches!{false}(result, source)
            }

            return
        }

        .prepareMatchIndex(source)
        if repeated
        {
            .compress!{true}(result, source)
        }
        else
        {
            .compress!{false}(result, source)
        }
    }
}

public impl Deflate
{
    // Selects optional work done by [[Core.Compress.Deflate.compress]].
    #[Swag.EnumFlags]
    enum CompressionFlags
    {
        Zero = 0           // No optional work
        ComputeAdler32     // Computes the Adler-32 checksum of the source, which a zlib trailer needs
        Default = ComputeAdler32     // Computes the Adler-32 checksum
    }

    // Selects the compression effort, which sets how many match candidates are searched.
    //
    // Any value from 0 to 10 is accepted; levels up to 3 take each match at once instead of
    // lazily checking the next position.
    #[Swag.Incomplete]
    enum CompressionLevel: u32
    {
        NoCompression   = 0      // Stores the data in raw blocks
        BestSpeed       = 1      // Fastest compression, lowest ratio
        Default         = 6      // Balance between speed and ratio
        BestCompression = 9      // High ratio, slower
        UberCompression = 10     // Maximum search effort
    }

    // Selects how matches are searched and how blocks are coded.
    enum CompressionStrategy
    {
        Default         // Searches matches and picks the best block coding
        Filtered        // Ignores matches of five bytes or less, which suits filtered image data
        HuffmanOnly     // Codes literals only, without any match search
        Rle             // Matches only runs of the previous byte
        Fixed           // Codes every block with the static Huffman codes
        FastMatches     // Trades some compression ratio for less indexing on large streams
    }

    // Releases the compressor state.
    mtd opDrop()
        where ends .state
    {
        if .state
        {
            #[Swag.Trusted("The compressor comes from 'init', and nothing uses it after this")]
            {
                Memory.free(.state, #sizeof(Compressor))
            }
        }
    }

    // Prepares the compressor for `level` and `strategy`.
    //
    // Compressed streams allocate the dictionary on first use and reset it for later streams.
    // `flags` selects optional work, such as the checksum a zlib trailer needs.
    mtd init(level = CompressionLevel.Default, strategy = CompressionStrategy.Default, flags = CompressionFlags.Default)
    {
        .stored    = level == .NoCompression
        .initFlags = flags
        if .stored
        {
            return
        }

        if not .state
        {
            #[Swag.Trusted("The block has the size and the alignment of the compressor, whose fields are all numbers")]
            {
                .state = cast(*Compressor, Memory.alloc(#sizeof(Compressor), alignment: #alignof(Compressor), hint: #stringof(Compressor)))
            }
        }

        let d = .state
        #[Swag.Trusted("The field is in the compressor, and only numbers come before it. The indexes after it are written before a search reads them")]
        {
            Memory.clear(d, cast(u64, cast([*] u8, ref d.next[0]) - cast([*] u8, d)))
        }

        .setup(createCompFlagsFromZipParams(level, strategy))
    }

    // Compresses `src` and appends one complete Deflate stream to `result`.
    //
    // `src` may borrow from `result`; its bytes are preserved before output can reallocate it.
    // [[Core.Compress.Deflate.init]] must be called before each call. Fails with
    // [[Core.Errors.UnsupportedFormatError]] when `src` holds more than `Swag.U32.Max` bytes.
    mtd compress(result: *Array!{u8}, src: [..] const u8) fail
        where ends result
    {
        try .compressFragment(result, src, continued: false)
    }

    internal mtd compressFragment(result: *Array!{u8}, src: [..] const u8, continued: bool) fail
        where ends result
    {
        if src.count > Swag.U32.Max
        {
            fail UnsupportedFormatError{"source buffer too big"}
        }

        Swag.assert(.stored or .state != null, "'init' not called")
        if overlapsStorage(result, src)
        {
            var copy: Array!{u8}
            copy.add(src)
            .writeFragment(result, copy.toSlice(), continued)
        }
        else
        {
            .writeFragment(result, src, continued)
        }
    }

    // Compresses `source`, which shares no storage with `result`.
    private mtd writeFragment(result: *Array!{u8}, source: [..] const u8, continued: bool)
        where ends result
    {
        if .stored
        {
            .writeStoredBlocks(result, source, continued)
        }
        else
        {
            let d = unwrap .state
            if d.compressFlags & RleMatches
            {
                .compressRuns(result, source)
            }
            else if not (d.compressFlags & MaxProbesMask)
            {
                .compressLiterals(result, source)
            }
            else
            {
                .compressMatches(result, source)
            }

            d.lookaheadPos = cast(u32, source.count)
            d.dictSize     = Math.min(d.lookaheadPos, cast(u32, LzDictSize))
            .flushBlock(result, source, finish: true, continued: continued)
        }

        if has(.initFlags, CompressionFlags.ComputeAdler32)
        {
            .adler.reset()
            .adler.update(source)
        }
    }
}
