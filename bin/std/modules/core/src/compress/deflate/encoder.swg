// @LICENCE: MIT
// @ORIGIN: miniz, https://github.com/richgel999/miniz
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /bin/THIRDPARTY.md#miniz

#global namespace Compress
#global #[Swag.Safety(.Overflow, false)]

using Core.Errors, Math

internal
{
    const PackedCodeSizeSymsSwizzle: [?] u8 = [
        16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    const Bitmasks: [17] u32 = [
        0x0000, 0x0001, 0x0003, 0x0007, 0x000F, 0x001F, 0x003F, 0x007F, 0x00FF, 0x01FF, 0x03FF, 0x07FF, 0x0FFF, 0x1FFF, 0x3FFF, 0x7FFF, 0xFFFF]

    const LenExtra: [256] u8 = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3,
        4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
        5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
        5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 0]

    const LenSym: [256] u16 = [
        257, 258, 259, 260, 261, 262, 263, 264, 265, 265, 266, 266, 267, 267, 268, 268, 269, 269, 269, 269, 270, 270, 270, 270, 271, 271, 271, 271, 272, 272, 272, 272,
        273, 273, 273, 273, 273, 273, 273, 273, 274, 274, 274, 274, 274, 274, 274, 274, 275, 275, 275, 275, 275, 275, 275, 275, 276, 276, 276, 276, 276, 276, 276, 276,
        277, 277, 277, 277, 277, 277, 277, 277, 277, 277, 277, 277, 277, 277, 277, 277, 278, 278, 278, 278, 278, 278, 278, 278, 278, 278, 278, 278, 278, 278, 278, 278,
        279, 279, 279, 279, 279, 279, 279, 279, 279, 279, 279, 279, 279, 279, 279, 279, 280, 280, 280, 280, 280, 280, 280, 280, 280, 280, 280, 280, 280, 280, 280, 280,
        281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281, 281,
        282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282, 282,
        283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283, 283,
        284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 284, 285]

    const SmallDistSym: [512] u8 = [
        0, 1, 2, 3, 4, 4, 5, 5, 6, 6, 6, 6, 7, 7, 7, 7, 8, 8, 8, 8, 8, 8, 8, 8, 9, 9, 9, 9, 9, 9, 9, 9, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 11, 11, 11, 11, 11, 11,
        11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 13,
        13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14,
        14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14,
        14, 14, 14, 14, 14, 14, 14, 14, 14, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15,
        15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16,
        16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16,
        16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16,
        16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17,
        17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17,
        17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17,
        17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17]

    const SmallDistExtra: [512] u8 = [
        0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 5, 5, 5, 5, 5, 5, 5, 5,
        5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
        6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
        6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
        7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
        7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
        7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
        7, 7, 7, 7, 7, 7, 7, 7]

    const LargeDistExtra: [128] u8 = [
        0, 0, 8, 8, 9, 9, 9, 9, 10, 10, 10, 10, 10, 10, 10, 10, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12,
        12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13,
        13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13]

    const LargeDistSym: [128] u8 = [
        0, 0, 18, 19, 20, 20, 21, 21, 22, 22, 22, 22, 23, 23, 23, 23, 24, 24, 24, 24, 24, 24, 24, 24, 25, 25, 25, 25, 25, 25, 25, 25, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26,
        26, 26, 26, 26, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28,
        28, 28, 28, 28, 28, 28, 28, 28, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29]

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

        lookaheadPos:     u32              // Source position of the first byte not yet coded.
        dictSize:         u32              // Number of already coded bytes a match can reach back into.
        lzCodeBufAddr:    maybe [*] u8     // Next free byte of 'lzCodeBuf'.
        lzFlags:          maybe *u8        // Flag byte of the current group of eight records, one bit per match.
        outputBufAddr:    maybe [*] u8     // Next output byte of the block being coded.
        outputBufEndAddr: maybe [*] u8     // Limit past which a block no longer fits the output buffer.
        numFlagsLeft:     u32              // Records left before 'lzFlags' is full.
        totalLzBytes:     u32              // Input bytes covered by the pending records.
        lzCodeBufDictPos: u32              // Source position of the first byte covered by the pending records.

        bitsIn:    u32     // Number of valid bits in 'bitBuffer'.
        bitBuffer: u32     // Output bits not yet written as a whole byte.

        savedMatchDist: u32     // Distance of the match deferred by lazy parsing.
        savedMatchLen:  u32     // Length of the match deferred by lazy parsing, or zero.
        savedLit:       u32     // Literal to emit if the deferred match loses to the next one.

        outBufOfs: u64     // Offset in the destination where the next block is written.

        // Frequencies for the literal/length, distance, and code-length tables.
        huffCount:     [MaxHuffTables, MaxHuffSymbols] u16
        huffCodes:     [MaxHuffTables, MaxHuffSymbols] u16     // Huffman code of each symbol, bit-reversed for output.
        huffCodeSizes: [MaxHuffTables, MaxHuffSymbols] u8      // Huffman code length of each symbol.

        lzCodeBuf: [LzCodeBufSize] u8     // Pending literal and match records of the current block.

        outputBuf: [OutBufSize] u8     // Staging buffer used when the destination lacks room for a whole block.

        // Inserted links are overwritten before each valid search. The bucket
        // heads and the final unindexed position are reset for every stream.
        next:  [LzDictSize * 2] u16     // Previous position with the same four-byte hash.
        hash:  [LzHashSize] u16         // Most recent position of each four-byte hash.
        hash3: [LzHashSize] u16         // Most recent position of each three-byte sequence.
        prev3: [LzDictSize] u16         // Position that held a three-byte sequence before this one.
    }

    #assert(Reflection.isPod(Compressor))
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

        if strategy == .Filtered
        {
            compFlags |= FilterMatches
        }
        else if strategy == .HuffmanOnly
        {
            compFlags &= ~MaxProbesMask
        }
        else if strategy == .Fixed
        {
            compFlags |= ForceAllStaticBlocks
        }
        else if strategy == .Rle
        {
            compFlags |= RleMatches
        }
        else if strategy == .FastMatches
        {
            compFlags = GreedyParsing | FastMatching | NumProbes[1]
        }

        return compFlags
    }

    mtd setup(flags: u32)
    {
        with let state = unwrap .state
        {
            .compressFlags    = flags
            .maxProbes[0]     = 1 + ((flags & 0xFFF) + 2) / 3
            .greedyParsing    = (flags & GreedyParsing) != 0
            .maxProbes[1]     = 1 + (((flags & 0xFFF) >> 2) + 2) / 3
            .lzCodeBufAddr    = ref .lzCodeBuf[1]
            .lzFlags          = ref .lzCodeBuf[0]
            .numFlagsLeft     = 8
            .outputBufAddr    = .outputBuf
            .outputBufEndAddr = .outputBuf
        }
    }

    mtd recordLiteral(lit: u8)
    {
        let d = unwrap .state

        d.totalLzBytes += 1
        let lzCodeBufAddr = unwrap d.lzCodeBufAddr
        deref lzCodeBufAddr = lit
        d.lzCodeBufAddr     += 1
        let lzFlags = unwrap d.lzFlags
        deref lzFlags = cast(u8, (deref lzFlags >> 1))

        d.numFlagsLeft -= 1
        if d.numFlagsLeft == 0
        {
            d.numFlagsLeft  = 8
            d.lzFlags       = d.lzCodeBufAddr
            d.lzCodeBufAddr += 1
        }

        d.huffCount[0, lit] += 1
    }

    mtd recordMatch(matchLen: u32, md: u32)
    {
        var matchDist = md
        let d         = unwrap .state

        d.totalLzBytes += matchLen

        let lzCodeBufAddr = unwrap d.lzCodeBufAddr
        lzCodeBufAddr[0] = cast(u8, (matchLen - MinMatchLen))

        matchDist        -= 1
        lzCodeBufAddr[1] = Math.byteAt(matchDist, 0)
        lzCodeBufAddr[2] = Math.byteAt(matchDist, 1)
        d.lzCodeBufAddr  += 3

        let lzFlags = unwrap d.lzFlags
        deref lzFlags  = cast(u8, ((deref lzFlags >> 1) | 0x80))
        d.numFlagsLeft -= 1
        if d.numFlagsLeft == 0
        {
            d.numFlagsLeft  = 8
            d.lzFlags       = d.lzCodeBufAddr
            d.lzCodeBufAddr += 1
        }

        let s0 = SmallDistSym[matchDist & 511]
        let s1 = LargeDistSym[(matchDist >> 8) & 127]
        d.huffCount[1, (matchDist < 512) ? s0 : s1]    += 1
        d.huffCount[0, LenSym[matchLen - MinMatchLen]] += 1
    }

    // Fifteen consecutive chain entries can be checked together once their links are
    // known to be contiguous. The caller charges five groups of three probes.
    #[Swag.Inline, Swag.Safety(.All, false)]
    mtd canSkipConsecutiveProbes(current: [*] const u8, pos, origin, maxDist, length: u32, boundary: u16)->bool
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
        let nearer  = Simd.load(ref d.next[pos - 7])
        let farther = Simd.load(ref d.next[pos - 15])
        if not Simd.allTrue(nearer == Simd.splat(cast(u16, (next - 7))) + Offsets) or
           not Simd.allTrue(farther == Simd.splat(cast(u16, (next - 15))) + Offsets)
        {
            return false
        }

        // The sixteen-byte loads include one leading byte before the first candidate.
        let oldest     = current - distance
        let ending     = Simd.load(oldest + length - 1)
        let before     = Simd.load(oldest + length - 2)
        let pair       = Math.littleEndianToNative(boundary)
        let last       = cast(u8, pair & 255)
        let nextBeyond = cast(u8, pair >> 8)
        let matches    = (ending == Simd.splat(nextBeyond)) & (before == Simd.splat(last))
        return (Simd.bitmask(matches) & 0xFFFE) == 0
    }

    #[Swag.Safety(.All, false)]
    mtd findMatch!{DETECT_RUNS: bool}(current: [*] const u8, laPos, maxDist, maxMatchLen: u32, matchDistAddr, matchLenAddr: *u32)
    {
        let d = unwrap .state

        var matchLen = deref matchLenAddr
        if maxMatchLen <= matchLen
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

        // An improving match must include both bytes at the current boundary.
        var boundarySource = current + matchLen - 1
        var boundary       = cast([*] const u16, boundarySource)[0]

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
                    nextProbePos = d.next[probePos]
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
                    if cast([*] const u16, boundarySource - dist)[0] == boundary
                    {
                        break
                    }
                }

                probe()
                probe()
                probe()

                // A candidate accepted above bypasses the batch check. Long
                // chains of failures can advance several groups at once.
                while DETECT_RUNS and
                      numProbesLeft > 5 and
                      .canSkipConsecutiveProbes(current, probePos, laPos, maxDist, matchLen, boundary)
                {
                    probePos      -= 15
                    numProbesLeft -= 5
                }
            }

            if not dist
            {
                break
            }

            let candidate = current - dist
            var probeLen: u32
            while maxMatchLen - probeLen >= #sizeof(Simd.U8x16)
            {
                let equalMask = Simd.bitmask(Simd.load(current + probeLen) == Simd.load(candidate + probeLen))
                if equalMask != 0xFFFF
                {
                    probeLen += Math.trailingZeros((~equalMask) & 0xFFFF)
                    break
                }

                probeLen += #sizeof(Simd.U8x16)
            }

            while probeLen < maxMatchLen
            {
                if current[probeLen] != candidate[probeLen]
                {
                    break
                }

                probeLen += 1
            }

            if probeLen > matchLen
            {
                deref matchDistAddr = dist
                deref matchLenAddr  = probeLen
                matchLen = probeLen
                if matchLen == maxMatchLen
                {
                    return
                }

                boundarySource = current + matchLen - 1
                boundary       = cast([*] const u16, boundarySource)[0]
            }
        }
    }

    // Recovers a three-byte match, which the four-byte chain cannot hold.
    //
    // One candidate and one comparison: 'prev3' already names the position that held this
    // sequence before the current one, so there is nothing to walk. It runs only where the
    // chain came back with nothing, which is exactly where three bytes are worth the pair of
    // codes they cost. The caller guarantees three bytes remain at the current position.
    #[Swag.Safety(.All, false)]
    mtd findShortMatch(current: [*] const u8, origin, history: u32, matchDistAddr, matchLenAddr: *u32)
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

        let candidate = current - dist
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
            if d.outputBufAddr < d.outputBufEndAddr
            {
                let outputBufAddr = unwrap d.outputBufAddr
                deref outputBufAddr = cast(u8, d.bitBuffer)
                d.outputBufAddr     += 1
            }

            d.bitBuffer >>= 8
            d.bitsIn    -= 8
        }
    }

    func radixSortSyms(numSyms: u32, sym0, sym1: [*] SymFreq)->[*] SymFreq
    {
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
            let pHist  = cast([*] u32, ref hist[pass << 8])
            var curOfs = 0

            var offsets: [256] u32
            for i in 256
            {
                offsets[i] = curOfs
                curOfs     += pHist[i]
            }

            for i in numSyms
            {
                let offsetIndex = (curSym[i].key >> passShift) & 0xFF_u16
                var ptr         = ref offsets[offsetIndex]
                newSym[deref ptr] = curSym[i]
                deref ptr         += 1
            }

            swap(ref curSym, ref newSym)
            passShift += 8_u16
        }

        return curSym
    }

    func calculateMinimumRedundancy(symFreq: [*] SymFreq, n: u32)
    {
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

            // Assign the available leaves at each depth their final code length.
        }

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

    func huffmanEnforceMaxCodeSize(numCodes: [*] s32, codeListLen, maxCodeSize: u32)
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

            let syms = radixSortSyms(numUsedSyms, syms0, syms1)
            calculateMinimumRedundancy(syms, numUsedSyms)

            for i in numUsedSyms
            {
                numCodes[syms[i].key] += 1
            }

            huffmanEnforceMaxCodeSize(numCodes, numUsedSyms, codeSizeLimit)

            Memory.clear(ref d.huffCodeSizes[tableNum], #sizeof(d.huffCodeSizes[tableNum]))
            Memory.clear(ref d.huffCodes[tableNum], #sizeof(d.huffCodes[tableNum]))

            for var i = 1, j = numUsedSyms; i <= codeSizeLimit; i += 1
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

        for i in tableLen
        {
            var revCode  = 0_u32
            let codeSize = d.huffCodeSizes[tableNum, i]
            if codeSize == 0
            {
                continue
            }

            var cde = nextCode[codeSize]
            nextCode[codeSize] += 1
            for var l = codeSize; l > 0; l -= 1
            {
                revCode = (revCode << 1) | (cde & 1)
                cde     >>= 1
            }

            d.huffCodes[tableNum, i] = cast(u16, revCode)
        }
    }

    mtd startStaticBlock()
    {
        let d = unwrap .state

        var i = 0
        while i <= 143
        {
            d.huffCodeSizes[0, i] = 8
            i += 1
        }

        while i <= 255
        {
            d.huffCodeSizes[0, i] = 9
            i += 1
        }

        while i <= 279
        {
            d.huffCodeSizes[0, i] = 7
            i += 1
        }

        while i <= 287
        {
            d.huffCodeSizes[0, i] = 8
            i += 1
        }

        Memory.set(d.huffCodeSizes[1], 5, 32)

        .optimizeHuffmanTable(0, 288, 15, true)
        .optimizeHuffmanTable(1, 32, 15, true)

        .putBits(1, 2)
    }

    #[Swag.Mixin]
    mtd rlePrevCodeSize()
    {
        if rleRepeatCount
        {
            let d = unwrap .state
            if rleRepeatCount < 3
            {
                d.huffCount[2, prevCodeSize] = cast(u16, (d.huffCount[2, prevCodeSize] + rleRepeatCount))
                while rleRepeatCount
                {
                    packedCodeSizes[numPackedCodeSizes] = prevCodeSize
                    numPackedCodeSizes += 1
                    rleRepeatCount     -= 1
                }
            }
            else
            {
                d.huffCount[2, 16]                  = cast(u16, (d.huffCount[2, 16] + 1))
                packedCodeSizes[numPackedCodeSizes] = 16
                numPackedCodeSizes                  += 1
                packedCodeSizes[numPackedCodeSizes] = cast(u8, (rleRepeatCount - 3))
                numPackedCodeSizes                  += 1
            }

            rleRepeatCount = 0
        }
    }

    #[Swag.Mixin]
    mtd rleZeroCodeSize()
    {
        if rleZCount
        {
            if rleZCount < 3
            {
                d.huffCount[2, 0] = cast(u16, (d.huffCount[2, 0] + rleZCount))
                while rleZCount
                {
                    packedCodeSizes[numPackedCodeSizes] = 0
                    numPackedCodeSizes += 1
                    rleZCount -= 1
                }
            }
            else if rleZCount <= 10
            {
                d.huffCount[2, 17]                  = cast(u16, (d.huffCount[2, 17] + 1))
                packedCodeSizes[numPackedCodeSizes] = 17
                numPackedCodeSizes                  += 1
                packedCodeSizes[numPackedCodeSizes] = cast(u8, (rleZCount - 3))
                numPackedCodeSizes                  += 1
            }
            else
            {
                d.huffCount[2, 18]                  = cast(u16, (d.huffCount[2, 18] + 1))
                packedCodeSizes[numPackedCodeSizes] = 18
                numPackedCodeSizes                  += 1
                packedCodeSizes[numPackedCodeSizes] = cast(u8, (rleZCount - 11))
                numPackedCodeSizes                  += 1
            }

            rleZCount = 0
        }
    }

    mtd startDynamicBlock()
    {
        let d = unwrap .state

        var codeSizesToPack: [MaxHuffSymbols0 + MaxHuffSymbols1] u8
        var packedCodeSizes: [MaxHuffSymbols0 + MaxHuffSymbols1] u8
        var prevCodeSize = 0xFF_u8

        d.huffCount[0, 256] = 1

        .optimizeHuffmanTable(0, MaxHuffSymbols0, 15, false)
        .optimizeHuffmanTable(1, MaxHuffSymbols1, 15, false)

        var numLitCodes = 286_u32
        while numLitCodes > 257
        {
            if d.huffCodeSizes[0, numLitCodes - 1]
            {
                break
            }

            numLitCodes -= 1
        }

        var numDistCodes = 30_u32
        while numDistCodes > 1
        {
            if d.huffCodeSizes[1, numDistCodes - 1]
            {
                break
            }

            numDistCodes -= 1
        }

        Memory.copy(ref codeSizesToPack[0], ref d.huffCodeSizes[0, 0], cast(u64, numLitCodes))
        Memory.copy(cast([*] u8, ref codeSizesToPack[0]) + numLitCodes, ref d.huffCodeSizes[1, 0], cast(u64, numDistCodes))
        let totalCodeSizesToPack = numLitCodes + numDistCodes
        var numPackedCodeSizes   = 0
        var rleZCount            = 0
        var rleRepeatCount       = 0

        Memory.clear(ref d.huffCount[2, 0], cast(u64, #sizeof(d.huffCount[2, 0])) * MaxHuffSymbols2)
        for i in totalCodeSizesToPack
        {
            let codeSize = codeSizesToPack[i]
            if not codeSize
            {
                .rlePrevCodeSize()
                rleZCount += 1
                if rleZCount == 138
                {
                    .rleZeroCodeSize()
                }
            }
            else
            {
                .rleZeroCodeSize()
                if codeSize != prevCodeSize
                {
                    .rlePrevCodeSize()
                    d.huffCount[2, codeSize] = cast(u16, (d.huffCount[2, codeSize] + 1))
                    packedCodeSizes[numPackedCodeSizes] = codeSize
                    numPackedCodeSizes       += 1
                }
                else
                {
                    rleRepeatCount += 1
                    if rleRepeatCount == 6
                    {
                        .rlePrevCodeSize()
                    }
                }
            }

            prevCodeSize = codeSize
        }

        if rleRepeatCount
        {
            .rlePrevCodeSize()
        }
        else
        {
            .rleZeroCodeSize()
        }

        .optimizeHuffmanTable(2, MaxHuffSymbols2, 7, false)

        .putBits(2, 2)
        .putBits(numLitCodes - 257, 5)
        .putBits(numDistCodes - 1, 5)

        var numBitLengths = 18_u32
        while numBitLengths >= 0
        {
            if d.huffCodeSizes[2, PackedCodeSizeSymsSwizzle[numBitLengths]]
            {
                break
            }

            numBitLengths -= 1
        }

        numBitLengths = Math.max(4, numBitLengths + 1)
        .putBits(numBitLengths - 4, 4)
        for i in numBitLengths
        {
            .putBits(cast(u32, d.huffCodeSizes[2, PackedCodeSizeSymsSwizzle[i]]), 3)
        }

        var packedCodeSizesIndex = 0
        while packedCodeSizesIndex < numPackedCodeSizes
        {
            let cde = packedCodeSizes[packedCodeSizesIndex]
            packedCodeSizesIndex += 1
            .putBits(cast(u32, d.huffCodes[2, cde]), cast(u32, d.huffCodeSizes[2, cde]))
            if cde >= 16
            {
                const p = [2, 3, 7]
                .putBits(cast(u32, packedCodeSizes[packedCodeSizesIndex]), cast(u32, p[cde - 16]))
                packedCodeSizesIndex += 1
            }
        }
    }

    mtd compressLzCodes()->bool
    {
        let d           = unwrap .state
        var output      = unwrap d.outputBufAddr
        let limit       = unwrap d.outputBufEndAddr
        var pending     = cast(u64, d.bitBuffer)
        var pendingBits = d.bitsIn

        #[Swag.Mixin]
        func drainBytes()
        {
            let count = pendingBits >> 3
            if count and output < limit
            {
                // The block buffer has sixteen bytes past this logical limit.
                cast([*] u64, output)[0] = Math.littleEndianToNative(pending)
                output += Math.min(cast(u64, limit - output), cast(u64, count))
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

        var flags = 1_u32
        for var lzCodes = cast([*] u8, ref d.lzCodeBuf[0]); lzCodes < d.lzCodeBufAddr; flags >>= 1
        {
            if flags == 1
            {
                flags   = cast(u32, deref lzCodes) | 0x100
                lzCodes += 1
            }

            if flags & 1
            {
                let matchLen  = cast(u32, lzCodes[0])
                let matchDist = cast(u32, Math.make16(lzCodes[2], lzCodes[1]))
                lzCodes += 3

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
                                (cast(u64, matchLen & Bitmasks[lenExtra]) << lenBits) |
                                (cast(u64, d.huffCodes[1, distSymbol]) << distStart) |
                                (cast(u64, matchDist & Bitmasks[distExtra]) << (distStart + distBits))
                append(packed, distStart + distBits + distExtra)
            }
            else
            {
                let literal = deref lzCodes
                lzCodes += 1
                append(cast(u64, d.huffCodes[0, literal]), cast(u32, d.huffCodeSizes[0, literal]))
            }
        }

        append(cast(u64, d.huffCodes[0, 256]), cast(u32, d.huffCodeSizes[0, 256]))
        drainBytes()
        d.outputBufAddr = output
        d.bitBuffer     = cast(u32, pending)
        d.bitsIn        = pendingBits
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

    mtd flushBlock(result: *Array!{u8}, source: [..] const u8, finish: bool, continued = false)
    {
        let d = unwrap .state

        var outputBufStart: maybe [*] u8
        if result.capacity - result.count >= OutBufSize
        {
            outputBufStart = result.buffer + d.outBufOfs
        }
        else
        {
            outputBufStart = ref d.outputBuf[0]
        }

        // The aligned continuation can need two bytes for its header plus LEN/NLEN.
        const ContinuationBytes = 6
        d.outputBufAddr    = outputBufStart
        d.outputBufEndAddr = d.outputBufAddr + OutBufSize - 16 - (continued ? ContinuationBytes : 0)

        let numFlagsLeft = cast(u8, d.numFlagsLeft)
        let lzFlags      = unwrap d.lzFlags
        deref lzFlags   = cast(u8, (deref lzFlags >> numFlagsLeft))
        d.lzCodeBufAddr -= (d.numFlagsLeft == 8) ? 1 : 0

        .putBits(finish and not continued ? 1 : 0, 1)

        let savedOutputBuf = d.outputBufAddr
        let savedBitBuf    = d.bitBuffer
        let savedBitsIn    = d.bitsIn

        let compBlockSucceeded = .compressBlock((d.compressFlags & ForceAllStaticBlocks) or (d.totalLzBytes < 48))

        if d.totalLzBytes and
           (d.outputBufAddr - savedOutputBuf + 1) >= d.totalLzBytes and
           (d.lookaheadPos - d.lzCodeBufDictPos) <= d.dictSize
        {
            d.outputBufAddr = savedOutputBuf
            d.bitBuffer     = savedBitBuf
            d.bitsIn        = savedBitsIn
            .putBits(0, 2)
            if d.bitsIn
            {
                .putBits(0, 8 - d.bitsIn)
            }

            for 2
            {
                .putBits(d.totalLzBytes & 0xFFFF, 16)
                d.totalLzBytes ^= 0xFFFF
            }

            // Stored bytes are already aligned. The logical limit also applies
            // to the direct copy, just as it does to each call to putBits.
            let destination = unwrap d.outputBufAddr
            let count       = Math.min(cast(u64, d.totalLzBytes), cast(u64, (d.outputBufEndAddr - destination)))
            Memory.copy(destination, source.buffer + d.lzCodeBufDictPos, count)
            d.outputBufAddr += count
        }
        else if not compBlockSucceeded
        {
            d.outputBufAddr = savedOutputBuf
            d.bitBuffer     = savedBitBuf
            d.bitsIn        = savedBitsIn
            discard .compressBlock(true)
        }

        if continued
        {
            d.outputBufEndAddr += ContinuationBytes

            // An empty stored block ends this fragment on a byte boundary.
            .putBits(0, 3)
            if d.bitsIn
            {
                .putBits(0, 8 - d.bitsIn)
            }

            .putBits(0, 16)
            .putBits(0xFFFF, 16)
        }
        else if finish and d.bitsIn
        {
            .putBits(0, 8 - d.bitsIn)
        }

        Memory.clear(ref d.huffCount[0, 0], cast(u64, #sizeof(d.huffCount[0, 0])) * MaxHuffSymbols0)
        Memory.clear(ref d.huffCount[1, 0], cast(u64, #sizeof(d.huffCount[1, 0])) * MaxHuffSymbols1)

        d.lzCodeBufAddr    = cast([*] u8, ref d.lzCodeBuf[0]) + 1
        d.lzFlags          = ref d.lzCodeBuf[0]
        d.numFlagsLeft     = 8
        d.lzCodeBufDictPos += d.totalLzBytes
        d.totalLzBytes     = 0

        let n = cast(u64, (d.outputBufAddr - outputBufStart))
        if n != 0
        {
            if outputBufStart == ref d.outputBuf[0]
            {
                result.resize(result.count + n)
                Memory.copy(unwrap result.buffer + d.outBufOfs, d.outputBuf, cast(u64, n))
                d.outBufOfs += n
            }
            else
            {
                d.outBufOfs  += n
                result.count += n
            }
        }
    }

    mtd const shouldFlushBlock()->bool
    {
        let d = unwrap .state
        let recordsEnd = cast([*] u8, ref d.lzCodeBuf[LzCodeBufSize - 8])
        if d.lzCodeBufAddr > recordsEnd
        {
            return true
        }

        if d.totalLzBytes <= 31 * 1024
        {
            return false

            // Flush a large block when its records no longer promise useful compression.
        }

        let recordBytes    = cast(u32, (d.lzCodeBufAddr - cast([*] u8, ref d.lzCodeBuf[0])))
        let estimatedBytes = (recordBytes * 115) >> 7
        return estimatedBytes >= d.totalLzBytes
    }

    mtd writeStoredBlocks(result: *Array!{u8}, source: [..] const u8, continued: bool)
    {
        const HeaderBytes = 5
        let blockCount = source.count / StoredBlockBytes + 1
        result.reserve(result.count + source.count + blockCount * HeaderBytes)
        var output = result.storage() + result.count
        var offset = 0_u64
        for
        {
            let remaining = source.count - offset
            let final     = remaining < StoredBlockBytes
            let bytes     = Math.min(remaining, cast(u64, StoredBlockBytes))
            output[0] = final and not continued ? 1 : 0
            output[1] = cast(u8, (bytes & 255))
            output[2] = cast(u8, (bytes >> 8))
            output[3] = ~output[1]
            output[4] = ~output[2]
            if bytes
            {
                Memory.copy(output + HeaderBytes, source.buffer + offset, bytes)
            }

            output += HeaderBytes + bytes
            offset += bytes
            if final
            {
                break
            }
        }

        result.count += source.count + blockCount * HeaderBytes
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

        let sample  = source.buffer + (source.count - SampleBytes) / 2
        var matches = 0
        for index in SampleBytes / MinBulkRunBytes
        {
            let block = sample + index * MinBulkRunBytes
            if Deflate.allBytesMatch(block, MinBulkRunBytes, block[0])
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
    func allBytesMatch(source: [*] const u8, count: u32, value: u8)->bool
    {
        let pattern = Simd.splat(value)
        var offset  = 0_u32
        while count - offset >= 16
        {
            if Simd.anyTrue(Simd.load(source + offset) != pattern)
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
        let hash   = (window * LzHashMultiplier) >> LzHashDiscard
        let hash3  = ((window >> 8) * LzHash3Multiplier) >> LzHashDiscard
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
            Simd.store(ref d.next[pos], previous)
            Simd.store(ref d.prev3[pos], previous)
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

    mtd prepareMatchIndex(source: [..] const u8)
    {
        let d = unwrap .state
        if source.count <= 2048
        {
            // Small streams only visit buckets named by their four-byte windows.
            for offset in Math.max(source.count, 3_u64) - 3
            {
                let word  = Math.bigEndianToNative(cast([*] const u32, source.buffer + offset)[0])
                let hash  = (word * LzHashMultiplier) >> LzHashDiscard
                let hash3 = ((word >> 8) * LzHash3Multiplier) >> LzHashDiscard
                d.hash[hash]   = 0
                d.hash3[hash3] = 0
            }
        }
        else
        {
            Memory.clear(ref d.hash[0], #sizeof(d.hash))
            Memory.clear(ref d.hash3[0], #sizeof(d.hash3))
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
    {
        let d      = unwrap .state
        let input  = source.buffer
        let size   = cast(u32, source.count)
        var origin = 0_u32
        while origin < size
        {
            let count   = Math.min(size - origin, StoredBlockBytes)
            let current = input + origin
            let groups  = count >> 3
            let tail    = count & 7
            var target  = cast([*] u8, ref d.lzCodeBuf[0])
            for index in count
            {
                d.huffCount[0, current[index]] += 1
            }

            // Each group starts with a zero flag byte and holds eight literal bytes.
            for index in groups
            {
                let word = cast([*] const u64, current + index * 8)[0]
                target[0] = 0
                cast([*] u64, target + 1)[0] = word
                target    += 9
            }

            target[0] = 0
            if tail
            {
                Memory.copy(target + 1, current + groups * 8, tail)
            }

            d.lzCodeBufAddr = target + 1 + tail
            d.lzFlags       = target
            d.numFlagsLeft  = 8 - tail
            d.totalLzBytes  = count
            origin          += count
            if count == StoredBlockBytes
            {
                let lookahead = Math.min(size - (origin - 1), MaxMatchLen)
                d.lookaheadPos = origin
                d.dictSize     = Math.min(origin - 1, LzDictSize - lookahead) + 1
                .flushBlock(result, source, finish: false)
            }
        }

        d.lookaheadPos = origin
        d.dictSize     = Math.min(origin, LzDictSize)
    }

    // Distance-one parsing needs no match index.
    mtd compressRuns(result: *Array!{u8}, source: [..] const u8)
    {
        let d      = unwrap .state
        let input  = source.buffer
        let size   = cast(u32, source.count)
        var origin = 0_u32
        while origin < size
        {
            let lookahead = Math.min(size - origin, MaxMatchLen)
            var run       = 0_u32
            if origin and (origin & LzDictSizeMask) != 1 and lookahead >= MinMatchLen
            {
                let current = input + origin
                let pattern = cast([*] const u32, current - 1)[0]
                if pattern == (pattern & 255) * 0x01010101
                {
                    let value    = cast(u8, (pattern & 255))
                    let repeated = Simd.splat(value)
                    run = MinMatchLen
                    while lookahead - run >= 16
                    {
                        let mask = Simd.bitmask(Simd.load(current + run) == repeated)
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
                .recordLiteral(input[origin])
            }

            origin += length
            if .shouldFlushBlock()
            {
                d.lookaheadPos = origin
                d.dictSize     = Math.min(origin - length, LzDictSize - lookahead) + length
                .flushBlock(result, source, finish: false)
            }
        }

        d.lookaheadPos = origin
        d.dictSize     = Math.min(origin, LzDictSize)
    }

    #[Swag.Inline, Swag.Safety(.All, false)]
    func quickMatchLength(current, previous: [*] const u8, lookahead: u32)->u32
    {
        var length = 4_u32
        while lookahead - length >= 16
        {
            let equal = Simd.bitmask(Simd.load(current + length) == Simd.load(previous + length))
            if equal != 0xFFFF
            {
                return length + Math.trailingZeros((~equal) & 0xFFFF)
            }

            length += 16
        }

        while length < lookahead and current[length] == previous[length]
        {
            length += 1
        }

        return length
    }

    #[Swag.Safety(.All, false)]
    mtd compressFastMatches!{Tagged: bool}(result: *Array!{u8}, source: [..] const u8)
    {
        let d         = unwrap .state
        let input     = source.buffer
        let inputSize = cast(u32, source.count)

        // Reuse the chain storage for the two recent positions and any hash tags.
        const TagBits = 8_u32
        const TagMask = (1_u32 << TagBits) - 1
        #assert(LzHashSize * #sizeof(u32) <= LzDictSize * 2 * #sizeof(u16))
        let matchHeads = cast([*] u32, ref d.next[0])
        Memory.clear(matchHeads, LzHashSize * #sizeof(u32))
        #static if Tagged
        {
            Memory.clear(ref d.hash[0], #sizeof(d.hash))
        }

        Memory.clear(ref d.hash3[0], #sizeof(d.hash3))
        var origin = 0_u32
        while origin < inputSize
        {
            let current         = input + origin
            let lookahead       = Math.min(inputSize - origin, MaxMatchLen)
            let history         = Math.min(origin, LzDictSize - lookahead)
            var length          = 1_u32
            var matchedDistance = 0_u32
            if lookahead >= 4
            {
                let word   = cast([*] const u32, current)[0]
                let window = Math.bigEndianToNative(word)
                let mixed  = window * LzHashMultiplier
                let key    = mixed >> LzHashDiscard
                let tag    = (mixed >> (LzHashDiscard - TagBits)) & TagMask
                let key3   = ((window >> 8) * LzHash3Multiplier) >> LzHashDiscard
                var heads  = matchHeads[key]
                var tags   = Tagged ? cast(u32, d.hash[key]) : 0_u32
                let head3  = d.hash3[key3]
                matchHeads[key] = (heads << 16) | cast(u32, cast(u16, origin))
                #static if Tagged
                {
                    d.hash[key] = cast #wrap (u16, (tags << TagBits) | tag)
                }

                d.hash3[key3] = cast(u16, origin)

                // A tag rules out a collision without reading the candidate bytes.
                // Always check the distance and bytes, including after a position wrap.
                for 2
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
                        let candidate = current - distance
                        if cast([*] const u32, candidate)[0] == word
                        {
                            let count = quickMatchLength(current, candidate, lookahead)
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
                        let candidate  = current - shortDistance
                        let difference = Math.bigEndianToNative(cast([*] const u32, candidate)[0]) ^ window
                        if (difference >> 8) == 0
                        {
                            length = difference ? 3 : quickMatchLength(current, candidate, lookahead)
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
                .recordLiteral(current[0])
            }

            origin += length
            if .shouldFlushBlock()
            {
                d.lookaheadPos = origin
                d.dictSize     = history + length
                .flushBlock(result, source, finish: false)
            }
        }

        d.lookaheadPos = origin
        d.dictSize     = Math.min(origin, LzDictSize)
    }

    mtd compress!{DETECT_RUNS: bool}(result: *Array!{u8}, source: [..] const u8)
    {
        let d         = unwrap .state
        let input     = source.buffer
        let inputSize = cast(u32, source.count)
        var origin:   u32
        var position: u32

        while origin < inputSize
        {
            // Add a position to the chains as soon as its four-byte window enters lookahead.
            let lookahead = Math.min(inputSize - origin, MaxMatchLen)
            let history   = Math.min(origin, LzDictSize - lookahead)
            let limit     = Math.max(origin + lookahead, 3_u32) - 3
            if DETECT_RUNS and
               limit - position >= MinBulkRunBytes and
               Deflate.allBytesMatch(input + position, limit - position + 3, input[position])
            {
                .linkRepeatedWindows(position, limit - position, input[position])
                position = limit
            }

            while position < limit
            {
                let window = Math.bigEndianToNative(cast([*] const u32, input + position)[0])
                let hash   = (window * LzHashMultiplier) >> LzHashDiscard
                let hash3  = ((window >> 8) * LzHash3Multiplier) >> LzHashDiscard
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

            let current = input + origin
            let curPos  = origin & LzDictSizeMask
            .findMatch!{DETECT_RUNS}(current, origin, history, lookahead, ref curMatchDist, ref curMatchLen)
            if not curMatchDist and history and lookahead >= MinMatchLen
            {
                .findShortMatch(current, origin, history, ref curMatchDist, ref curMatchLen)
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
                        d.savedLit       = current[0]
                        d.savedMatchDist = curMatchDist
                        d.savedMatchLen  = curMatchLen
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
                .recordLiteral(current[0])
            }
            else if d.greedyParsing or (curMatchLen >= 128)
            {
                .recordMatch(curMatchLen, curMatchDist)
                lenToMove = curMatchLen
            }
            else
            {
                d.savedLit       = current[0]
                d.savedMatchDist = curMatchDist
                d.savedMatchLen  = curMatchLen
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

        d.lookaheadPos = origin
        d.dictSize     = Math.min(origin, LzDictSize)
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
    {
        Memory.delete(.state)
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
            .state = cast(*Compressor, Memory.alloc(#sizeof(Compressor), alignment: #alignof(Compressor), hint: #stringof(Compressor)))
        }

        let d     = .state
        let bytes = cast([*] u8, ref d.next[0]) - cast([*] u8, d)
        Memory.clear(d, cast(u64, bytes))
        .setup(createCompFlagsFromZipParams(level, strategy))
    }

    // Compresses `src` and appends one complete Deflate stream to `result`.
    //
    // `src` may borrow from `result`; its bytes are preserved before output can reallocate it.
    // [[Core.Compress.Deflate.init]] must be called before each call. Fails with
    // [[Core.Errors.UnsupportedFormatError]] when `src` holds more than `Swag.U32.Max` bytes.
    mtd compress(result: *Array!{u8}, src: [..] const u8) fail
    {
        try .compressFragment(result, src, continued: false)
    }

    internal mtd compressFragment(result: *Array!{u8}, src: [..] const u8, continued: bool) fail
    {
        if src.count > Swag.U32.Max
        {
            fail UnsupportedFormatError{"source buffer too big"}
        }

        Swag.assert(.stored or .state != null, "'init' not called")

        var sourceCopy: Array!{u8}
        var source = src
        if src.count and result.capacity and result.buffer
        {
            let sourceData = src.buffer
            if sourceData < result.buffer + result.capacity and result.buffer < sourceData + src.count
            {
                sourceCopy.add(src)
                source = sourceCopy.toSlice()
            }
        }

        if .stored
        {
            .writeStoredBlocks(result, source, continued)
        }
        else
        {
            let d = unwrap .state
            d.outBufOfs = result.count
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
                let repeated = Deflate.hasRepeatedRuns(source)
                if (d.compressFlags & FastMatching) and source.count >= 2048 and not repeated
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
                }
                else
                {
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

            .flushBlock(result, source, finish: true, continued: continued)
            Swag.assert(d.lookaheadPos == source.count)
        }

        if has(.initFlags, CompressionFlags.ComputeAdler32)
        {
            .adler.reset()
            .adler.update(source)
        }
    }
}
