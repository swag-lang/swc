//! Format: WebP still-image decoder component.
//! Supported: RIFF WebP containing lossy VP8 or lossless VP8L still images, including supported alpha chunks.
//! Not supported: Animated WebP and unsupported alpha preprocessing or compression methods.
//! Role: This file owns VP8L transforms, Huffman decoding, and pixel reconstruction.
//
#global namespace Webp

using Core, Core.Errors, Core.Math.Simd

// @LICENCE: BSD-3-Clause
// @ORIGIN: Go x/image VP8L decoder, https://github.com/golang/image/tree/master/vp8l
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#go-x-image

const LOSSLESS_COLOR_CACHE_MULTIPLIER = 0x1E35A7BD_u32
const LOSSLESS_LUT_BITS               = 9_u32
const LOSSLESS_LUT_MASK               = (1 << LOSSLESS_LUT_BITS) - 1
const LOSSLESS_PAIR_PREFIX_BITS       = 12
const LOSSLESS_PAIR_PREFIX_SIZE       = 1 << LOSSLESS_PAIR_PREFIX_BITS
const LOSSLESS_MAX_BYTE_LAYOUT_GROUPS = 32
const LOSSLESS_SHORT_GREEN_SYMBOLS    = 232_u32

// The largest alphabet is green with 2,048 cache entries. A direct entry
// therefore fits a 12-bit symbol with a 4-bit length plus one.
const LOSSLESS_LUT_SYMBOL_BITS = 12
const LOSSLESS_LUT_SYMBOL_MASK = 0xFFF
const LOSSLESS_LUT_NODE_BASE   = (LOSSLESS_LUT_BITS + 2) << LOSSLESS_LUT_SYMBOL_BITS

// The node encoding needs at most twice the 12-bit symbol space, below this tag.
const LOSSLESS_LUT_TAIL_BASE      = 0xE000
const LOSSLESS_LEAF_NODE          = -1_s32
const LOSSLESS_MAX_CODE_LENGTH    = 15_u32
const LOSSLESS_LITERAL_CODES      = 256_u32
const LOSSLESS_LENGTH_CODES       = 24_u32
const LOSSLESS_DISTANCE_CODES     = 40_u32
const LOSSLESS_HUFFMAN_TREES      = 5
const LOSSLESS_MAX_HUFFMAN_GROUPS = 2600

const LOSSLESS_HUFF_GREEN    = 0
const LOSSLESS_HUFF_RED      = 1
const LOSSLESS_HUFF_BLUE     = 2
const LOSSLESS_HUFF_ALPHA    = 3
const LOSSLESS_HUFF_DISTANCE = 4

const LOSSLESS_TRANSFORM_PREDICTOR      = 0_u32
const LOSSLESS_TRANSFORM_CROSS_COLOR    = 1_u32
const LOSSLESS_TRANSFORM_SUBTRACT_GREEN = 2_u32
const LOSSLESS_TRANSFORM_COLOR_INDEXING = 3_u32
const LOSSLESS_TRANSFORM_COUNT          = 4

const LOSSLESS_DISTANCE_MAP: [120] u8 = [
    0x18, 0x07, 0x17, 0x19, 0x28, 0x06, 0x27, 0x29, 0x16, 0x1A,
    0x26, 0x2A, 0x38, 0x05, 0x37, 0x39, 0x15, 0x1B, 0x36, 0x3A,
    0x25, 0x2B, 0x48, 0x04, 0x47, 0x49, 0x14, 0x1C, 0x35, 0x3B,
    0x46, 0x4A, 0x24, 0x2C, 0x58, 0x45, 0x4B, 0x34, 0x3C, 0x03,
    0x57, 0x59, 0x13, 0x1D, 0x56, 0x5A, 0x23, 0x2D, 0x44, 0x4C,
    0x55, 0x5B, 0x33, 0x3D, 0x68, 0x02, 0x67, 0x69, 0x12, 0x1E,
    0x66, 0x6A, 0x22, 0x2E, 0x54, 0x5C, 0x43, 0x4D, 0x65, 0x6B,
    0x32, 0x3E, 0x78, 0x01, 0x77, 0x79, 0x53, 0x5D, 0x11, 0x1F,
    0x64, 0x6C, 0x42, 0x4E, 0x76, 0x7A, 0x21, 0x2F, 0x75, 0x7B,
    0x31, 0x3F, 0x63, 0x6D, 0x52, 0x5E, 0x00, 0x74, 0x7C, 0x41,
    0x4F, 0x10, 0x20, 0x62, 0x6E, 0x30, 0x73, 0x7D, 0x51, 0x5F,
    0x40, 0x72, 0x7E, 0x61, 0x6F, 0x50, 0x71, 0x7F, 0x60, 0x70]

const LOSSLESS_CODE_LENGTH_ORDER: [19] u8 = [
    17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]

const LOSSLESS_REPEAT_BITS:    [3] u8 = [2, 3, 7]
const LOSSLESS_REPEAT_OFFSETS: [3] u8 = [3, 3, 11]
const LOSSLESS_ALPHABET_SIZES: [LOSSLESS_HUFFMAN_TREES] u32 = [
    LOSSLESS_LITERAL_CODES + LOSSLESS_LENGTH_CODES,
    LOSSLESS_LITERAL_CODES,
    LOSSLESS_LITERAL_CODES,
    LOSSLESS_LITERAL_CODES,
    LOSSLESS_DISTANCE_CODES]

struct LosslessBitReader
{
    late ptr:  [*] const u8
    late last: [*] const u8
    bits:      u64
    nBits:     u32
}

impl LosslessBitReader
{
    #[Swag.Inline]
    mtd refill()
    {
        if .last - .ptr >= 8 and .nBits <= 8
        {
            // The eighth byte remains available for the next refill.
            let word = cast([*] const u64, .ptr)[0] & 0x00FFFFFFFFFFFFFF_u64
            .bits  |= word << .nBits
            .ptr   += 7
            .nBits += 56
        }
        else
        {
            .bits  |= cast(u64, deref .ptr) << .nBits
            .ptr   += 1
            .nBits += 8
        }
    }

    mtd read(count: u32)->u32 fail
    {
        if count > 32
        {
            fail InvalidFormatError{"WebP bit field exceeds 32 bits"}
        }

        while .nBits < count
        {
            if .ptr >= .last
            {
                fail InvalidFormatError{"WebP data ends inside the lossless bitstream"}
            }

            .refill()
        }

        let mask  = count == 32 ? 0xFFFFFFFF_u64 : ((1_u64 << count) - 1)
        let value = cast(u32, (.bits & mask))
        .bits  >>= count
        .nBits -= count
        return value
    }
}

struct LosslessHuffmanNode
{
    symbol:   u32
    children: s32
}

struct LosslessHuffmanTree
{
    nodes:     Array!{LosslessHuffmanNode}
    nodeCount: u32
    maxLength: u32
    lut:       [1 << LOSSLESS_LUT_BITS] u16
    tails:     Array!{u16}
}

struct LosslessHuffmanGroup
{
    trees:        [LOSSLESS_HUFFMAN_TREES] LosslessHuffmanTree
    literalTable: Array!{u32}
    literalMask:  u32
}

impl LosslessHuffmanGroup
{
    mtd buildLiteralTable()
        where ends .literalTable
    {
        const PrefixBits = 8_u32
        let maxBits = .trees[LOSSLESS_HUFF_RED].maxLength +
                      .trees[LOSSLESS_HUFF_BLUE].maxLength +
                      .trees[LOSSLESS_HUFF_ALPHA].maxLength
        if maxBits > PrefixBits and .trees[LOSSLESS_HUFF_ALPHA].maxLength
        {
            return
        }

        // Many opaque literals fit together in a short prefix even when
        // uncommon red and blue symbols need longer codes.
        let count = 1_u32 << Math.min(maxBits, PrefixBits)
        var filled:  u32
        var entries: [1 << PrefixBits] u32
        for prefix in count
        {
            var bits = cast(u32, prefix)
            let red  = .trees[LOSSLESS_HUFF_RED].lut[bits & LOSSLESS_LUT_MASK]
            if not red or red >= LOSSLESS_LUT_NODE_BASE
            {
                continue
            }

            let redBits = cast(u32, red >> LOSSLESS_LUT_SYMBOL_BITS) - 1
            bits >>= redBits
            let blue = .trees[LOSSLESS_HUFF_BLUE].lut[bits & LOSSLESS_LUT_MASK]
            if not blue or blue >= LOSSLESS_LUT_NODE_BASE
            {
                continue
            }

            let blueBits = cast(u32, blue >> LOSSLESS_LUT_SYMBOL_BITS) - 1
            bits >>= blueBits
            let alpha = .trees[LOSSLESS_HUFF_ALPHA].lut[bits & LOSSLESS_LUT_MASK]
            if not alpha or alpha >= LOSSLESS_LUT_NODE_BASE
            {
                continue
            }

            let length = redBits + blueBits + (alpha >> LOSSLESS_LUT_SYMBOL_BITS)

            if length > PrefixBits + 1
            {
                continue
            }

            // The green byte stores the combined bit count plus one.
            filled += 1
            entries[prefix] = cast(u32, red & LOSSLESS_LUT_SYMBOL_MASK) | (length << 8) |
                              (cast(u32, blue & LOSSLESS_LUT_SYMBOL_MASK) << 16) |
                              (cast(u32, alpha & LOSSLESS_LUT_SYMBOL_MASK) << 24)
        }

        if not filled or filled < count / 2
        {
            return
        }

        .literalMask = count - 1
        .literalTable.resize(count)
        Memory.copy(.literalTable.storage(), ref entries[0], count * #sizeof(u32))
    }

    #[Swag.Inline]
    mtd readLiteral(reader: *LosslessBitReader, green: u32)->u32 fail
    {
        if not .literalTable.isEmpty()
        {
            let entry = .literalTable.storage()[reader.bits & .literalMask]

            // A zero entry falls back to the individual trees below.
            let bits = ((entry >> 8) & 0xFF) - #wrap 1
            if bits <= reader.nBits
            {
                reader.bits  >>= bits
                reader.nBits -= bits
                return (entry & 0xFFFF00FF) | (green << 8)
            }
        }

        let red       = try .trees[LOSSLESS_HUFF_RED].next(reader)
        let blue      = try .trees[LOSSLESS_HUFF_BLUE].next(reader)
        let alphaTree = ref .trees[LOSSLESS_HUFF_ALPHA]
        let alpha     = alphaTree.maxLength ? (try alphaTree.next(reader)) : alphaTree.nodes[0].symbol
        return red | (green << 8) | (blue << 16) | (alpha << 24)
    }
}

struct LosslessTransform
{
    kind:     u32
    oldWidth: s32
    bits:     u32
    pixels:   Array!{u8}
}

func losslessTileCount(size: s32, bits: u32)->s32 => (size + cast(s32, (1 << bits)) - 1) >> bits

func losslessReverseByte(value: u8)->u8
{
    var v = value
    v = cast(u8, (((v & 0x55) << 1) | ((v >> 1) & 0x55)))
    v = cast(u8, (((v & 0x33) << 2) | ((v >> 2) & 0x33)))
    return cast(u8, ((cast(u32, (v & 0x0F)) << 4) | (v >> 4)))
}

func losslessTreeError() fail
{
    fail InvalidFormatError{"WebP lossless Huffman tree is inconsistent"}
}

impl LosslessHuffmanTree
{
    #[Swag.Inline]
    private mtd cacheLeaf(symbol, code, codeLength: u32)
    {
        let prefix = cast(u32, Math.reverse(cast(u16, code))) >> (16 - codeLength)
        let count  = 1_u32 << (LOSSLESS_LUT_BITS - codeLength)
        let entry  = cast(u16, (((codeLength + 1) << LOSSLESS_LUT_SYMBOL_BITS) | symbol))
        for i in count
        {
            .lut[prefix | (i << codeLength)] = entry
        }
    }

    mtd insert(symbol, code, codeLength: u32) fail
    {
        if symbol > LOSSLESS_LUT_SYMBOL_MASK or codeLength > LOSSLESS_MAX_CODE_LENGTH
        {
            try losslessTreeError()
        }

        if codeLength == 0
        {
            let leaf = cast(u16, ((codeLength + 1) << LOSSLESS_LUT_SYMBOL_BITS) | symbol)
            for i in .lut.count
            {
                .lut[i] = leaf
            }

            .nodes[0].children = LOSSLESS_LEAF_NODE
            .nodes[0].symbol   = symbol
            return
        }

        var baseCode: u32
        if codeLength > LOSSLESS_LUT_BITS
        {
            let shift = codeLength - LOSSLESS_LUT_BITS
            baseCode = cast(u32, Math.reverse(cast(u16, code >> shift))) >> (16 - LOSSLESS_LUT_BITS)
        }
        else
        {
            .cacheLeaf(symbol, code, codeLength)
        }

        var node      = 0_u32
        var jump      = LOSSLESS_LUT_BITS
        var remaining = codeLength
        while remaining
        {
            remaining -= 1
            if node >= .nodeCount
            {
                try losslessTreeError()
            }

            switch .nodes[node].children
            {
            case LOSSLESS_LEAF_NODE:
                try losslessTreeError()

            case 0:
                if .nodeCount + 2 > .nodes.count
                {
                    try losslessTreeError()
                }

                .nodes[node].children = cast(s32, .nodeCount)
                .nodeCount += 2
            }

            node = cast(u32, .nodes[node].children) + ((code >> remaining) & 1)
            if jump
            {
                jump -= 1
                if not jump and remaining
                {
                    if not .lut[baseCode]
                    {
                        .lut[baseCode] = cast(u16, LOSSLESS_LUT_NODE_BASE + node)
                    }

                    // A long prefix shares one branch. Track the width of its longest suffix.
                    .nodes[node].symbol = Math.max(.nodes[node].symbol, remaining)
                }
            }
        }

        if .nodes[node].children == 0
        {
            .nodes[node].children = LOSSLESS_LEAF_NODE
        }
        else if .nodes[node].children != LOSSLESS_LEAF_NODE
        {
            try losslessTreeError()
        }

        .nodes[node].symbol = symbol
    }

    mtd build(codeLengths: [..] const u32) fail
        where ends .nodes
        where ends .tails
    {
        var symbolCount: u32
        var lastSymbol:  u32
        var maxLength:   u32
        for symbol in codeLengths.count
        {
            let length = codeLengths[symbol]
            if length
            {
                symbolCount += 1
                lastSymbol  = cast(u32, symbol)
                maxLength   = Math.max(maxLength, length)
            }
        }

        if symbolCount == 0 or maxLength > LOSSLESS_MAX_CODE_LENGTH
        {
            try losslessTreeError()
        }

        .maxLength = symbolCount == 1 ? 0 : maxLength
        .tails.clear()
        .nodes.resize(2 * symbolCount - 1)
        .nodeCount = 1
        Memory.clear(cast([*] void, .nodes.storage()), .nodes.count * #sizeof(LosslessHuffmanNode))
        Memory.clear(ref .lut[0], #sizeof(.lut))

        if symbolCount == 1
        {
            try .insert(lastSymbol, 0, 0)
            return
        }

        var histogram: [LOSSLESS_MAX_CODE_LENGTH + 1] u32
        for length in codeLengths
        {
            if length
            {
                histogram[length] += 1
            }
        }

        var nextCodes:   [LOSSLESS_MAX_CODE_LENGTH + 1] u32
        var currentCode: u32
        var length = 1_u64
        while length < nextCodes.count
        {
            currentCode       = (currentCode + histogram[length - 1]) << 1
            nextCodes[length] = currentCode
            length            += 1
        }

        if symbolCount >= 64 and
           lastSymbol <= LOSSLESS_LUT_SYMBOL_MASK and
           nextCodes[maxLength] + histogram[maxLength] == (1_u32 << maxLength)
        {
            .buildComplete(codeLengths, ref histogram, ref nextCodes, maxLength)
            return
        }

        for symbol in codeLengths.count
        {
            let length = codeLengths[symbol]
            if not length
            {
                continue
            }

            let code = nextCodes[length]
            nextCodes[length] += 1
            try .insert(cast(u32, symbol), code, length)
        }

        if maxLength > LOSSLESS_LUT_BITS
        {
            .buildTails()
        }
    }

    // A complete canonical tree occupies contiguous code slots at every depth.
    // Its leaves come first at each depth. The branches link to consecutive pairs
    // in the following level, so no insertion needs to walk from the root.
    #[Swag.NoInline]
    private mtd buildComplete(codeLengths: [..] const u32, histogram, firstCodes: *const ([LOSSLESS_MAX_CODE_LENGTH + 1] u32), maxLength: u32)
    {
        var levelOffsets: [LOSSLESS_MAX_CODE_LENGTH + 1] u32
        var written:      u32
        for level in maxLength + 1
        {
            let slots  = (1_u32 << level) - (deref firstCodes)[level]
            let leaves = (deref histogram)[level]
            let next   = written + slots
            levelOffsets[level] = written
            for branch in slots - leaves
            {
                .nodes[written + leaves + branch].children = cast(s32, (next + 2 * branch))
            }

            written = next
        }

        .nodeCount = written
        var ranks: [LOSSLESS_MAX_CODE_LENGTH + 1] u32
        for symbol in codeLengths.count
        {
            let length = codeLengths[symbol]
            if not length
            {
                continue
            }

            let rank = ranks[length]
            let code = (deref firstCodes)[length] + rank
            let node = levelOffsets[length] + rank
            .nodes[node].symbol   = cast(u32, symbol)
            .nodes[node].children = LOSSLESS_LEAF_NODE
            ranks[length]         += 1
            if length <= LOSSLESS_LUT_BITS
            {
                .cacheLeaf(cast(u32, symbol), code, length)
            }
            else
            {
                let width       = length - LOSSLESS_LUT_BITS
                let primaryCode = code >> width
                let prefix      = cast(u32, Math.reverse(cast(u16, primaryCode))) >> (16 - LOSSLESS_LUT_BITS)
                let branch      = levelOffsets[LOSSLESS_LUT_BITS] + primaryCode - (deref firstCodes)[LOSSLESS_LUT_BITS]
                .lut[prefix] = cast(u16, (LOSSLESS_LUT_NODE_BASE + branch))
                .nodes[branch].symbol = Math.max(.nodes[branch].symbol, width)
            }
        }

        if maxLength > LOSSLESS_LUT_BITS
        {
            .buildTails()
        }
    }

    // Only long prefixes use these tables. Keep the extra storage bounded per tree.
    private mtd buildTails()
    {
        const MaxEntries = 256_u64
        for prefix in .lut.count
        {
            let entry = .lut[prefix]
            if entry < LOSSLESS_LUT_NODE_BASE
            {
                continue
            }

            let node  = entry - LOSSLESS_LUT_NODE_BASE
            let width = .nodes[node].symbol
            let base  = .tails.count
            let count = 1_u32 << width
            if not width or base + count > MaxEntries
            {
                continue
            }

            .lut[prefix] = cast(u16, (LOSSLESS_LUT_TAIL_BASE | (width << 8) | cast(u32, base)))
            .tails.resize(base + count)
            for key in count
            {
                var child    = cast(u32, node)
                var consumed = 0_u32
                while consumed < width and .nodes[child].children > 0
                {
                    child    = cast(u32, .nodes[child].children) + ((key >> consumed) & 1)
                    consumed += 1
                }

                if .nodes[child].children == LOSSLESS_LEAF_NODE
                {
                    .tails[base + key] = cast(u16, ((consumed + 1) << LOSSLESS_LUT_SYMBOL_BITS) | .nodes[child].symbol)
                }
            }
        }
    }

    mtd buildSimple(symbolCount: u32, symbols: [2] u32, alphabetSize: u32) fail
        where ends .nodes
    {
        .maxLength = symbolCount - 1
        .tails.clear()
        .nodes.resize(2 * symbolCount - 1)
        .nodeCount = 1
        Memory.clear(cast([*] void, .nodes.storage()), .nodes.count * #sizeof(LosslessHuffmanNode))
        Memory.clear(ref .lut[0], #sizeof(.lut))

        // Both symbols have width one, so the smaller symbol has code zero.
        var ordered = symbols
        if symbolCount == 2 and ordered[1] < ordered[0]
        {
            swap(ref ordered[0], ref ordered[1])
        }

        for i in symbolCount
        {
            if ordered[i] >= alphabetSize
            {
                try losslessTreeError()
            }

            try .insert(ordered[i], i, symbolCount - 1)
        }
    }

    #[Swag.Inline]
    mtd next!{INLINE_TAIL: bool = false}(reader: *LosslessBitReader)->u32 fail
    {
        if reader.nBits < LOSSLESS_LUT_BITS and reader.ptr < reader.last
        {
            reader.refill()
        }

        if reader.nBits >= LOSSLESS_LUT_BITS
        {
            let entry = cast(u32, .lut[reader.bits & LOSSLESS_LUT_MASK])
            if entry and entry < LOSSLESS_LUT_NODE_BASE
            {
                let consumed = (entry >> LOSSLESS_LUT_SYMBOL_BITS) - 1
                reader.bits  >>= consumed
                reader.nBits -= consumed
                return entry & LOSSLESS_LUT_SYMBOL_MASK
            }

            if entry >= LOSSLESS_LUT_TAIL_BASE
            {
                #static if INLINE_TAIL
                {
                    return try .nextInlineTail(reader, entry)
                }
                else
                {
                    return try .nextTail(reader, entry)
                }
            }

            reader.bits  >>= LOSSLESS_LUT_BITS
            reader.nBits -= LOSSLESS_LUT_BITS
            if entry
            {
                return try .nextNode(reader, entry - LOSSLESS_LUT_NODE_BASE)
            }
        }

        return try .nextNode(reader, 0)
    }

    #[Swag.NoInline]
    private mtd nextTail(reader: *LosslessBitReader, descriptor: u32)->u32 fail
    {
        return try .nextInlineTail(reader, descriptor)
    }

    #[Swag.Inline]
    private mtd nextInlineTail(reader: *LosslessBitReader, descriptor: u32)->u32 fail
    {
        let base     = descriptor & 0xFF
        let width    = (descriptor >> 8) & 7
        let key      = (reader.bits >> LOSSLESS_LUT_BITS) & ((1_u32 << width) - 1)
        let entry    = .tails[base + key]
        let consumed = LOSSLESS_LUT_BITS - 1 + (entry >> LOSSLESS_LUT_SYMBOL_BITS)
        if entry and consumed <= reader.nBits
        {
            reader.bits  >>= consumed
            reader.nBits -= consumed
            return entry & LOSSLESS_LUT_SYMBOL_MASK
        }

        // The unconsumed primary prefix leads back to the same subtree.
        return try .nextNode(reader, 0)
    }

    #[Swag.NoInline]
    private mtd nextNode(reader: *LosslessBitReader, startNode: u32)->u32 fail
    {
        var node = startNode
        while true
        {
            if node >= .nodeCount
            {
                try losslessTreeError()
            }

            if .nodes[node].children == LOSSLESS_LEAF_NODE
            {
                return .nodes[node].symbol
            }

            if reader.nBits == 0
            {
                if reader.ptr >= reader.last
                {
                    fail InvalidFormatError{"WebP data ends inside a Huffman code"}
                }

                reader.bits  = deref reader.ptr
                reader.ptr   += 1
                reader.nBits = 8
            }

            node         = cast(u32, .nodes[node].children) + cast(u32, (reader.bits & 1))
            reader.bits  >>= 1
            reader.nBits -= 1
        }
    }
}

#[Swag.Inline]
func losslessDistance(width: s32, code: u32)->s32
{
    if code > LOSSLESS_DISTANCE_MAP.count
    {
        return cast(s32, code) - LOSSLESS_DISTANCE_MAP.count
    }

    let distanceCode = cast(s32, LOSSLESS_DISTANCE_MAP[code - 1])
    let yOffset      = distanceCode >> 4
    let xOffset      = 8 - (distanceCode & 0x0F)
    let distance     = yOffset * width + xOffset
    return Math.max(distance, 1)
}

func losslessDecodeCodeLengths(reader: *LosslessBitReader, destination: [..] u32, codeLengthCodeLengths: [..] const u32) fail
{
    var tree: LosslessHuffmanTree
    try tree.build(codeLengthCodeLengths)

    var maxSymbol = destination.count
    if try reader.read(1)
    {
        let countBits = 2 + 2 * (try reader.read(3))
        maxSymbol = cast(u64, (try reader.read(countBits))) + 2
        if maxSymbol > destination.count
        {
            fail InvalidFormatError{"WebP lossless code lengths exceed their alphabet"}
        }
    }

    var previousLength = 8_u32
    var symbol: u64
    while symbol < destination.count
    {
        if maxSymbol == 0
        {
            break
        }

        maxSymbol -= 1

        let codeLength = try tree.next(reader)
        if codeLength < 16
        {
            destination[symbol] = codeLength
            symbol += 1
            if codeLength
            {
                previousLength = codeLength
            }

            continue
        }

        if codeLength > 18
        {
            fail InvalidFormatError{"WebP lossless code-length repeat symbol is out of range"}
        }

        let repeatIndex = codeLength - 16
        let repeat      = try reader.read(LOSSLESS_REPEAT_BITS[repeatIndex]) + LOSSLESS_REPEAT_OFFSETS[repeatIndex]
        if symbol + repeat > destination.count
        {
            fail InvalidFormatError{"WebP lossless code-length repeat exceeds its alphabet"}
        }

        let repeatedLength = codeLength == 16 ? previousLength : 0_u32
        for repeat
        {
            destination[symbol] = repeatedLength
            symbol += 1
        }
    }
}

#[Swag.Propagate]
func losslessDecodeHuffmanTree(reader: *LosslessBitReader, tree: maybe *LosslessHuffmanTree, alphabetSize: u32) fail
    where ends tree.nodes
    where ends tree.tails
{
    if reader.read(1)
    {
        let symbolCount = reader.read(1) + 1
        let firstLength = 7 * reader.read(1) + 1
        var symbols: [2] u32
        symbols[0] = reader.read(firstLength)
        if symbolCount == 2
        {
            symbols[1] = reader.read(8)
        }

        if tree
        {
            tree.buildSimple(symbolCount, symbols, alphabetSize)
        }

        return
    }

    let codeCount = reader.read(4) + 4
    if codeCount > LOSSLESS_CODE_LENGTH_ORDER.count
    {
        losslessTreeError()
    }

    var codeLengthCodeLengths: [LOSSLESS_CODE_LENGTH_ORDER.count] u32
    for i in codeCount
    {
        codeLengthCodeLengths[LOSSLESS_CODE_LENGTH_ORDER[i]] = reader.read(3)
    }

    var codeLengths: Array!{u32}
    codeLengths.resize(alphabetSize)
    losslessDecodeCodeLengths(reader, codeLengths.toSlice(), Swag.makeSlice(ref codeLengthCodeLengths[0], codeLengthCodeLengths.count))
    if tree
    {
        tree.build(codeLengths.toSlice())
    }
}

#[Swag.Propagate]
func losslessDecodeHeader(reader: *LosslessBitReader, source: [..] const u8, width: *s32, height: *s32) fail
    where reader.last keeps source
    where reader.ptr keeps source
{
    reader.ptr   = source.buffer
    reader.last  = reader.ptr + source.count
    reader.bits  = 0
    reader.nBits = 0
    if reader.read(8) != 0x2F
    {
        fail InvalidFormatError{"WebP lossless stream does not start with the VP8L signature"}
    }

    deref width  = cast(s32, reader.read(14)) + 1
    deref height = cast(s32, reader.read(14)) + 1
    discard reader.read(1)
    if reader.read(3) != 0
    {
        fail UnsupportedFormatError{"WebP lossless stream uses an unsupported version"}
    }
}

#[Swag.Inline]
func losslessLz77Parameter(reader: *LosslessBitReader, symbol: u32)->u32 fail
{
    if symbol < 4
    {
        return symbol + 1
    }

    let extraBits = (symbol - 2) >> 1
    let offset    = (2 + (symbol & 1)) << extraBits
    if reader.nBits >= extraBits
    {
        let value = cast(u32, reader.bits & ((1_u64 << extraBits) - 1))
        reader.bits  >>= extraBits
        reader.nBits -= extraBits
        return offset + value + 1
    }

    return offset + (try reader.read(extraBits)) + 1
}

func losslessDecodeTransform(reader: *LosslessBitReader, transform: *LosslessTransform, width, height: s32)->s32 fail
{
    transform.oldWidth = width
    transform.kind     = try reader.read(2)

    switch transform.kind
    {
    case LOSSLESS_TRANSFORM_PREDICTOR, LOSSLESS_TRANSFORM_CROSS_COLOR:
        transform.bits = try reader.read(3) + 2
        try losslessDecodePixels(reader, ref transform.pixels, losslessTileCount(width, transform.bits), losslessTileCount(height, transform.bits), 0, false)
        return width

    case LOSSLESS_TRANSFORM_SUBTRACT_GREEN:
        return width

    case LOSSLESS_TRANSFORM_COLOR_INDEXING:
        let colorCount = try reader.read(8) + 1
        switch
        {
        case colorCount <= 2:  transform.bits = 3
        case colorCount <= 4:  transform.bits = 2
        case colorCount <= 16: transform.bits = 1
        default: transform.bits = 0
        }

        try losslessDecodePixels(reader, ref transform.pixels, cast(s32, colorCount), 1, 4 * 256, false)
        var offset = 4_u64
        while offset < transform.pixels.count
        {
            transform.pixels[offset + 0] = losslessWrap8(cast(s32, transform.pixels[offset + 0]) + cast(s32, transform.pixels[offset - 4]))
            transform.pixels[offset + 1] = losslessWrap8(cast(s32, transform.pixels[offset + 1]) + cast(s32, transform.pixels[offset - 3]))
            transform.pixels[offset + 2] = losslessWrap8(cast(s32, transform.pixels[offset + 2]) + cast(s32, transform.pixels[offset - 2]))
            transform.pixels[offset + 3] = losslessWrap8(cast(s32, transform.pixels[offset + 3]) + cast(s32, transform.pixels[offset - 1]))
            offset += 4
        }

        transform.pixels.resize(4 * 256)
        return losslessTileCount(width, transform.bits)

    default:
        fail InvalidFormatError{"WebP lossless stream uses a transform outside the VP8L set"}
    }
}

func losslessDecodeHuffmanGroups(reader: *LosslessBitReader, groups: *Array!{LosslessHuffmanGroup}, huffmanPixels: *Array!{u8}, huffmanBits: *u32, width, height: s32, topLevel: bool, colorCacheBits: u32) fail
    where ends groups
{
    var mapping:       Array!{s16}
    var maxGroupIndex: s32
    var groupCount = 1_s32

    if topLevel and (try reader.read(1))
    {
        deref huffmanBits = try reader.read(3) + 2
        let tileWidth  = losslessTileCount(width, deref huffmanBits)
        let tileHeight = losslessTileCount(height, deref huffmanBits)
        let tileCount  = tileWidth * tileHeight
        try losslessDecodePixels(reader, huffmanPixels, tileWidth, tileHeight, 0, false)
        let huffmanData = cast([*] u8, huffmanPixels.storage())

        var offset: u64
        while offset < huffmanPixels.count
        {
            let index = (cast(s32, huffmanData[offset]) << 8) | huffmanData[offset + 1]
            maxGroupIndex = Math.max(maxGroupIndex, index)
            offset        += 4
        }

        if maxGroupIndex >= LOSSLESS_MAX_HUFFMAN_GROUPS
        {
            fail UnsupportedFormatError{"WebP lossless stream uses too many Huffman groups"}
        }

        if maxGroupIndex >= 1000 or maxGroupIndex >= tileCount
        {
            mapping.resize(maxGroupIndex + 1)
            for i in mapping.count
            {
                mapping[i] = -1
            }

            groupCount = 0
            offset     = 0
            while offset < huffmanPixels.count
            {
                let index = (cast(s32, huffmanData[offset]) << 8) | huffmanData[offset + 1]
                if mapping[index] == -1
                {
                    mapping[index] = cast(s16, groupCount)
                    groupCount     += 1
                }

                huffmanData[offset]     = cast(u8, (mapping[index] >> 8))
                huffmanData[offset + 1] = cast(u8, mapping[index])
                offset += 4
            }
        }
        else
        {
            groupCount = maxGroupIndex + 1
        }
    }

    groups.resize(groupCount)
    let groupData = groups.storage()
    for realIndex in maxGroupIndex + 1
    {
        var group: maybe *LosslessHuffmanGroup
        if mapping.isEmpty()
        {
            group = groupData + realIndex
        }
        else if mapping[realIndex] != -1
        {
            group = groupData + mapping[realIndex]
        }

        for treeIndex in LOSSLESS_HUFFMAN_TREES
        {
            var alphabetSize = LOSSLESS_ALPHABET_SIZES[treeIndex]
            if treeIndex == LOSSLESS_HUFF_GREEN and colorCacheBits
            {
                alphabetSize += 1 << colorCacheBits
            }

            var tree: maybe *LosslessHuffmanTree
            if group
            {
                tree = ref group.trees[treeIndex]
            }

            try losslessDecodeHuffmanTree(reader, tree, alphabetSize)
        }

        if group
        {
            group.buildLiteralTable()
        }
    }
}

func losslessCopyRun(destination: [*] u32, distance, count: u64)
{
    let source = destination - distance
    if count <= 8
    {
        for i in count
        {
            destination[i] = source[i]
        }

        return
    }

    if distance == 1
    {
        let pixel = source[0]
        let block = Math.Simd.splat(pixel)
        var i: u64
        while count - i >= 4
        {
            Math.Simd.store(destination + i, block)
            i += 4
        }

        for j in i until count
        {
            destination[j] = pixel
        }

        return
    }

    // Copy the available seed pixels, then expand the run in disjoint chunks.
    var copied = Math.min(distance, count)
    Memory.copy(destination, source, copied * 4)
    while copied < count
    {
        let chunk = Math.min(copied, count - copied)
        Memory.copy(destination + copied, destination, chunk * 4)
        copied += chunk
    }
}

// A single tree with no length or cache symbols can skip the general run loop.
private func losslessHasOnlyLiterals(tree: *LosslessHuffmanTree)->bool
{
    let nodes = tree.nodes.storage()
    for i in tree.nodeCount
    {
        if nodes[i].children == LOSSLESS_LEAF_NODE and nodes[i].symbol >= LOSSLESS_LITERAL_CODES
        {
            return false
        }
    }

    return true
}

private func losslessUniformByteTree(tree: *LosslessHuffmanTree)->bool
{
    // An eight-level full tree with 256 byte symbols assigns code i to symbol i.
    return tree.maxLength == 8 and tree.nodes.count == 511 and tree.nodeCount == 511
}

#[Swag.Inline]
private func losslessLoadReversedBytes(source: [*] const u8, shift: u8)->Math.Simd.U8x16
{
    using Math.Simd
    var bytes = load(source)
    if shift
    {
        let mask = splat(0xFF_u8 >> shift)
        let next = load(source + 1)
        let low  = cast #bit(U8x16, (cast #bit(U16x8, bytes) >> shift))
        let high = cast #bit(U8x16, (cast #bit(U16x8, next) << (8 - shift)))
        bytes = (low & mask) | (high & ~mask)
    }

    return Math.reverse(bytes)
}

func losslessDecodeByteLiterals!{CHANNELS: u32}(reader: *LosslessBitReader, output: [*] u32, count: u64, color: u32)->bool
{
    using Math.Simd

    #[Swag.Inline]
    func readByte(source: [*] const u8, shift: u8)->u32
    {
        var byte = cast(u16, source[0])
        if shift
        {
            byte |= cast(u16, source[1]) << 8
        }

        return losslessReverseByte(cast(u8, ((byte >> shift) & 0xFF)))
    }

    // Prefetched data is still in the immutable source. Locate the current bit
    // and preserve the final partial byte for the next nested image or field.
    let shift  = cast(u8, ((8 - (reader.nBits & 7)) & 7))
    let extra  = cast(u64, shift != 0)
    let source = reader.ptr - ((reader.nBits + 7) >> 3)
    let bytes  = count * CHANNELS
    if cast(u64, reader.last - source) < bytes + extra
    {
        return false
    }

    #static if CHANNELS != 4
    {
        let colors = splat(color)
    }

    var index: u64
    while bytes - index * CHANNELS >= 16
    {
        let samples = losslessLoadReversedBytes(source + index * CHANNELS, shift)
        #static if CHANNELS == 4
        {
            const Order: [16] u8 = [1, 0, 2, 3, 5, 4, 6, 7, 9, 8, 10, 11, 13, 12, 14, 15]
            store(output + index, cast #bit(U32x4, shuffle(samples, cast #bit(U8x16, Order))))
            index += 4
        }
        else if CHANNELS == 3
        {
            const Order: [16] u8 = [1, 0, 2, 0x80, 4, 3, 5, 0x80, 7, 6, 8, 0x80, 10, 9, 11, 0x80]
            store(output + index, cast #bit(U32x4, shuffle(samples, cast #bit(U8x16, Order))) | colors)
            index += 4
        }
        else
        {
            let lo = widenLow(samples)
            let hi = widenHigh(samples)
            store(output + index, colors | (widenLow(lo) << 8))
            store(output + index + 4, colors | (widenHigh(lo) << 8))
            store(output + index + 8, colors | (widenLow(hi) << 8))
            store(output + index + 12, colors | (widenHigh(hi) << 8))
            index += 16
        }
    }

    for i in index until count
    {
        let next   = source + i * CHANNELS
        var result = color | (readByte(next, shift) << 8)
        #static if CHANNELS > 1
        {
            result |= readByte(next + 1, shift) | (readByte(next + 2, shift) << 16)
        }

        #static if CHANNELS == 4
        {
            result |= readByte(next + 3, shift) << 24
        }

        output[i] = result
    }

    reader.ptr   = source + bytes + extra
    reader.bits  = shift ? cast(u64, source[bytes] >> shift) : 0
    reader.nBits = shift ? 8 - cast(u32, shift) : 0
    return true
}

private struct LosslessByteLiteralLayout
{
    channels: u32
    color:    u32
}

private func losslessByteLiteralLayout(group: *LosslessHuffmanGroup)->LosslessByteLiteralLayout
{
    let green = ref group.trees[LOSSLESS_HUFF_GREEN]
    if not losslessUniformByteTree(green) or not losslessHasOnlyLiterals(green)
    {
        return {}
    }

    let red   = ref group.trees[LOSSLESS_HUFF_RED]
    let blue  = ref group.trees[LOSSLESS_HUFF_BLUE]
    let alpha = ref group.trees[LOSSLESS_HUFF_ALPHA]
    if losslessUniformByteTree(red) and losslessUniformByteTree(blue)
    {
        if losslessUniformByteTree(alpha)
        {
            return {4, 0}
        }

        if not alpha.maxLength
        {
            return {3, alpha.nodes[0].symbol << 24}
        }
    }
    else if not red.maxLength and not blue.maxLength and not alpha.maxLength
    {
        let color = red.nodes[0].symbol | (blue.nodes[0].symbol << 16) | (alpha.nodes[0].symbol << 24)
        return {1, color}
    }

    return {}
}

#[Swag.Inline]
private func losslessDecodeByteLayout(reader: *LosslessBitReader, layout: LosslessByteLiteralLayout, output: [*] u32, count: u64)->bool
{
    switch layout.channels
    {
    case 1:  return losslessDecodeByteLiterals!{1}(reader, output, count, layout.color)
    case 3:  return losslessDecodeByteLiterals!{3}(reader, output, count, layout.color)
    case 4:  return losslessDecodeByteLiterals!{4}(reader, output, count, 0)
    default: return false
    }
}

// Every tile then consumes the same canonical color bytes and emits the same constants.
private func losslessDecodeUniformByteGroups(reader: *LosslessBitReader, groups: [..] LosslessHuffmanGroup, output: [*] u32, pixelCount: u64)->bool
{
    let layout = losslessByteLiteralLayout(ref groups[0])
    if not layout.channels
    {
        return false
    }

    for index in 1 until groups.count
    {
        let other = losslessByteLiteralLayout(ref groups[index])
        if other.channels != layout.channels or other.color != layout.color
        {
            return false
        }
    }

    return losslessDecodeByteLayout(reader, layout, output, pixelCount)
}

#[Swag.Inline]
private func losslessCopyBackReference(reader: *LosslessBitReader, group: *LosslessHuffmanGroup, green: u32, width: s32, output: [*] u8, offset, byteCount: u64)->u64 fail
{
    let length         = try losslessLz77Parameter(reader, green - LOSSLESS_LITERAL_CODES)
    let distanceSymbol = try group.trees[LOSSLESS_HUFF_DISTANCE].next(reader)
    let distanceCode   = try losslessLz77Parameter(reader, distanceSymbol)
    let distance       = losslessDistance(width, distanceCode)
    let copyBytes      = cast(u64, length) * 4

    if distance <= 0 or cast(u64, distance) * 4 > offset or offset + copyBytes > byteCount
    {
        fail InvalidFormatError{"WebP lossless back-reference is outside the decoded image"}
    }

    losslessCopyRun(cast([*] u32, output + offset), cast(u64, distance), length)
    return copyBytes
}

// With constant secondary trees, the green symbol consumes the whole literal.
// Reference copies remain valid after pointwise palette mapping.
#[Swag.Inline]
private func losslessDecodeIndexedSpan(reader: *LosslessBitReader, group: *LosslessHuffmanGroup, palette: [*] const u32, width: s32, output: [*] u8, first, last, byteCount: u64)->u64 fail
{
    var offset = first
    while offset < last
    {
        let green = try group.trees[LOSSLESS_HUFF_GREEN].next!{true}(reader)
        if green < LOSSLESS_LITERAL_CODES
        {
            cast([*] u32, output + offset)[0] = palette[green]
            offset += 4
        }
        else
        {
            offset += try losslessCopyBackReference(reader, group, green, width, output, offset, byteCount)
        }
    }

    return offset
}

#[Swag.NoInline]
private func losslessDecodeIndexedLiterals(reader: *LosslessBitReader, group: *LosslessHuffmanGroup, palette: [*] const u32, width: s32, output: [*] u8, byteCount: u64) fail
{
    discard try losslessDecodeIndexedSpan(reader, group, palette, width, output, 0, byteCount, byteCount)
}

#[Swag.Inline]
private func losslessHuffmanGroupIndex(map: [*] const u8, tilesPerRow, x, y: s32, tileBits: u32, groupCount: u64)->u32 fail
{
    let mapIndex   = 4 * (tilesPerRow * (y >> tileBits) + (x >> tileBits))
    let groupIndex = (cast(u32, map[mapIndex]) << 8) | map[mapIndex + 1]
    if groupIndex >= groupCount
    {
        fail InvalidFormatError{"WebP lossless Huffman-group index is out of range"}
    }

    return groupIndex
}

#[Swag.NoInline]
private func losslessDecodeIndexedGroups(reader: *LosslessBitReader, groups: [..] LosslessHuffmanGroup, palette: [*] const u32, width: s32, output: [*] u8, byteCount: u64, huffmanBits: u32, huffmanMap: [*] const u8) fail
{
    let tileMask    = cast(s32, (1 << huffmanBits)) - 1
    let tilesPerRow = losslessTileCount(width, huffmanBits)
    var offset: u64
    var x, y:   s32
    while offset < byteCount
    {
        let groupIndex = try losslessHuffmanGroupIndex(huffmanMap, tilesPerRow, x, y, huffmanBits, groups.count)
        let endX       = Math.min((x | tileMask) + 1, width)
        let spanEnd    = offset + cast(u64, (endX - x)) * 4
        offset = try losslessDecodeIndexedSpan(reader, ref groups[groupIndex], palette, width, output, offset, spanEnd, byteCount)

        // Copy runs can cross more than one group or row boundary.
        x = endX + cast(s32, ((offset - spanEnd) >> 2))
        while x >= width
        {
            x -= width
            y += 1
        }
    }
}

#[Swag.Inline]
private func losslessConstantSecondaryChannels(group: *const LosslessHuffmanGroup)->bool
{
    return not group.trees[LOSSLESS_HUFF_RED].maxLength and
           not group.trees[LOSSLESS_HUFF_BLUE].maxLength and
           not group.trees[LOSSLESS_HUFF_ALPHA].maxLength
}

private func losslessBuildGreenRedPrefix(group: *const LosslessHuffmanGroup, table: [*] u32)->bool
{
    let greenTree = ref group.trees[LOSSLESS_HUFF_GREEN]
    let redTree   = ref group.trees[LOSSLESS_HUFF_RED]
    var filled: u32
    for prefix in LOSSLESS_PAIR_PREFIX_SIZE
    {
        let green = cast(u32, greenTree.lut[prefix & LOSSLESS_LUT_MASK])
        if not green or
           green >= LOSSLESS_LUT_NODE_BASE or
           (green & LOSSLESS_LUT_SYMBOL_MASK) >= LOSSLESS_LITERAL_CODES
        {
            continue
        }

        let gBits = (green >> LOSSLESS_LUT_SYMBOL_BITS) - 1
        let red   = cast(u32, redTree.lut[(prefix >> gBits) & LOSSLESS_LUT_MASK])
        if not red or red >= LOSSLESS_LUT_NODE_BASE
        {
            continue
        }

        let length = gBits + (red >> LOSSLESS_LUT_SYMBOL_BITS)
        if length > LOSSLESS_PAIR_PREFIX_BITS + 1
        {
            continue
        }

        table[prefix] = (length << 16) | ((green & LOSSLESS_LUT_SYMBOL_MASK) << 8) | (red & LOSSLESS_LUT_SYMBOL_MASK)
        filled        += 1
    }

    return filled >= LOSSLESS_PAIR_PREFIX_SIZE / 3
}

// Values that share a short green/red prefix can reuse one lookup. Copies
// and codes that need more bits still use the ordinary checked readers.
#[Swag.NoInline]
private func losslessDecodeGreenRedLiterals(reader: *LosslessBitReader, group: *LosslessHuffmanGroup, width: s32, output: [*] u8, byteCount: u64)->bool fail
{
    var table: [LOSSLESS_PAIR_PREFIX_SIZE] u32
    if not losslessBuildGreenRedPrefix(group, ref table[0])
    {
        return false
    }

    var offset: u64
    while offset < byteCount
    {
        if reader.nBits < LOSSLESS_LUT_BITS and reader.ptr < reader.last
        {
            reader.refill()
        }

        let pair = table[reader.bits & (LOSSLESS_PAIR_PREFIX_SIZE - 1)]
        let used = (pair >> 16) - #wrap 1
        if used <= reader.nBits
        {
            reader.bits  >>= used
            reader.nBits -= used
            let blue  = try group.trees[LOSSLESS_HUFF_BLUE].next(reader)
            let alpha = try group.trees[LOSSLESS_HUFF_ALPHA].next(reader)
            cast([*] u32, output + offset)[0] = (pair & 0xFFFF) | (blue << 16) | (alpha << 24)
            offset += 4
            continue
        }

        let green = try group.trees[LOSSLESS_HUFF_GREEN].next!{true}(reader)
        if green < LOSSLESS_LITERAL_CODES
        {
            cast([*] u32, output + offset)[0] = try group.readLiteral(reader, green)
            offset += 4
        }
        else if green < LOSSLESS_LITERAL_CODES + LOSSLESS_LENGTH_CODES
        {
            offset += try losslessCopyBackReference(reader, group, green, width, output, offset, byteCount)
        }
        else
        {
            fail InvalidFormatError{"WebP lossless color-cache index is out of range"}
        }
    }

    return true
}

// Cache layout eligibility once per group. Non-byte groups still consume one
// token at a time, and their references can advance into a later tile or row.
#[Swag.NoInline]
private func losslessDecodeMixedByteGroups(reader: *LosslessBitReader, groups: [..] LosslessHuffmanGroup, width: s32, output: [*] u8, byteCount: u64, huffmanBits: u32, huffmanMap: [*] const u8)->bool fail
{
    var layouts: [LOSSLESS_MAX_BYTE_LAYOUT_GROUPS] LosslessByteLiteralLayout
    var anyBytes = false
    for i in groups.count
    {
        let layout = losslessByteLiteralLayout(ref groups[i])
        layouts[i] = layout
        anyBytes   = anyBytes or layout.channels != 0
    }

    if not anyBytes
    {
        return false
    }

    let tileMask    = cast(s32, (1 << huffmanBits)) - 1
    let tilesPerRow = losslessTileCount(width, huffmanBits)
    var offset: u64
    var x, y:   s32
    while offset < byteCount
    {
        let groupIndex = try losslessHuffmanGroupIndex(huffmanMap, tilesPerRow, x, y, huffmanBits, groups.count)
        let endX       = Math.min((x | tileMask) + 1, width)
        let count      = cast(u64, (endX - x))
        let spanEnd    = offset + count * 4
        let group      = ref groups[groupIndex]
        if count >= 16 and losslessDecodeByteLayout(reader, layouts[groupIndex], cast([*] u32, output + offset), count)
        {
            offset = spanEnd
        }

        while offset < spanEnd
        {
            let green = try group.trees[LOSSLESS_HUFF_GREEN].next!{true}(reader)
            if green < LOSSLESS_LITERAL_CODES
            {
                cast([*] u32, output + offset)[0] = try group.readLiteral(reader, green)
                offset += 4
            }
            else if green < LOSSLESS_LITERAL_CODES + LOSSLESS_LENGTH_CODES
            {
                offset += try losslessCopyBackReference(reader, group, green, width, output, offset, byteCount)
            }
            else
            {
                fail InvalidFormatError{"WebP lossless color-cache index is out of range"}
            }
        }

        x = endX + cast(s32, ((offset - spanEnd) >> 2))
        while x >= width
        {
            x -= width
            y += 1
        }
    }

    return true
}

private func losslessHasShortGreenPrefix(tree: *const LosslessHuffmanTree)->bool
{
    const Leaves = LOSSLESS_LITERAL_CODES + LOSSLESS_LENGTH_CODES
    if tree.maxLength != 9 or tree.nodeCount != 2 * Leaves - 1
    {
        return false
    }

    for symbol in LOSSLESS_SHORT_GREEN_SYMBOLS
    {
        let prefix = Math.reverse(cast(u8, symbol))
        let entry  = cast(u16, (((8 + 1) << LOSSLESS_LUT_SYMBOL_BITS) | symbol))
        if tree.lut[prefix] != entry
        {
            return false
        }
    }

    return true
}

#[Swag.Inline]
private func losslessSaveByteCursor(reader: *LosslessBitReader, source: [*] const u8, shift: u8)
{
    reader.ptr   = source + cast(u64, shift != 0)
    reader.bits  = shift ? cast(u64, deref source >> shift) : 0
    reader.nBits = shift ? 8 - cast(u32, shift) : 0
}

#[Swag.Inline]
private func losslessDecodeShortGreenFallback(reader: *LosslessBitReader, group: *LosslessHuffmanGroup, width: s32, output: [*] u8, offset, byteCount: u64)->u64 fail
{
    let green = try group.trees[LOSSLESS_HUFF_GREEN].next!{true}(reader)
    if green < LOSSLESS_LITERAL_CODES
    {
        cast([*] u32, output + offset)[0] = try group.readLiteral(reader, green)
        return 4
    }

    if green >= LOSSLESS_LITERAL_CODES + LOSSLESS_LENGTH_CODES
    {
        fail InvalidFormatError{"WebP lossless color-cache index is out of range"}
    }

    return try losslessCopyBackReference(reader, group, green, width, output, offset, byteCount)
}

// Four pixels can share the byte path as long as all four green codes are
// short. Resume the checked entropy decoder at the first other prefix.
#[Swag.NoInline]
private func losslessDecodeShortGreenLiterals!{Channels: u32}(reader: *LosslessBitReader, group: *LosslessHuffmanGroup, width: s32, output: [*] u8, byteCount: u64, color: u32) fail
{
    using Math.Simd

    const RgbOrder  = cast(U8x16, [1_u8, 0, 2, 0x80, 4, 3, 5, 0x80, 7, 6, 8, 0x80, 10, 9, 11, 0x80])
    const RgbaOrder = cast(U8x16, [1_u8, 0, 2, 3, 5, 4, 6, 7, 9, 8, 10, 11, 13, 12, 14, 15])
    const Order     = Channels == 3 ? RgbOrder : RgbaOrder
    let colors = splat(color)
    var source = reader.ptr - ((reader.nBits + 7) >> 3)
    var shift  = cast(u8, ((8 - (reader.nBits & 7)) & 7))

    var offset:   u64
    var misses:   u32
    var advanced: bool
    while offset < byteCount
    {
        if byteCount - offset >= 16 and cast(u64, reader.last - source) >= 16 + cast(u64, shift != 0)
        {
            let samples = losslessLoadReversedBytes(source, shift)
            let rgba    = cast #bit(U32x4, shuffle(samples, Order))
            if allTrue((rgba & splat(0xFF00_u32)) < splat(LOSSLESS_SHORT_GREEN_SYMBOLS << 8))
            {
                store(output + offset, cast #bit(U8x16, (rgba | colors)))
                source   += 4 * Channels
                offset   += 16
                advanced = true
                misses   = 0
                continue
            }
        }

        if advanced
        {
            losslessSaveByteCursor(reader, source, shift)
            advanced = false
        }

        // Skip a bounded region when long codes prevent useful vector loads.
        if misses == 16
        {
            let end = Math.min(byteCount, offset + 256_u64 * 4)
            while offset < end
            {
                offset += try losslessDecodeShortGreenFallback(reader, group, width, output, offset, byteCount)
            }

            misses = 0
        }
        else
        {
            offset += try losslessDecodeShortGreenFallback(reader, group, width, output, offset, byteCount)
            misses += 1
        }

        source = reader.ptr - ((reader.nBits + 7) >> 3)
        shift  = cast(u8, ((8 - (reader.nBits & 7)) & 7))
    }

    if advanced
    {
        losslessSaveByteCursor(reader, source, shift)
    }
}

func losslessDecodePixels(reader: *LosslessBitReader, result: *Array!{u8}, width, height, minimumCapacity: s32, topLevel: bool, palette: maybe [*] const u32 = null, expanded: maybe *bool = null) fail
{
    var colorCacheBits:  u32
    var colorCacheShift: u32
    var colorCache:      Array!{u32}
    if try reader.read(1)
    {
        colorCacheBits = try reader.read(4)
        if colorCacheBits < 1 or colorCacheBits > 11
        {
            fail InvalidFormatError{"WebP lossless color-cache size is outside 1 to 11 bits"}
        }

        colorCacheShift = 32 - colorCacheBits
        colorCache.resize(1 << colorCacheBits)
    }

    var groups:        Array!{LosslessHuffmanGroup}
    var huffmanPixels: Array!{u8}
    var huffmanBits:   u32
    try losslessDecodeHuffmanGroups(reader, ref groups, ref huffmanPixels, ref huffmanBits, width, height, topLevel, colorCacheBits)

    var huffmanMask: s32
    var tilesPerRow: s32
    if huffmanBits
    {
        huffmanMask = cast(s32, (1 << huffmanBits)) - 1
        tilesPerRow = losslessTileCount(width, huffmanBits)
    }

    let pixelCount = cast(u64, width) * cast(u64, height)
    let byteCount  = pixelCount * 4
    if byteCount > 0x7FFFFFFF_u64
    {
        fail UnsupportedFormatError{"WebP image needs more than 2 GiB of decoded pixel memory"}
    }

    result.grow(Math.max(cast(u64, minimumCapacity), byteCount))
    result.count = byteCount
    let output    = cast([*] u8, result.storage())
    let groupData = groups.storage()

    if not huffmanBits and groupData[0].literalTable.count == 1
    {
        let green = ref groupData[0].trees[LOSSLESS_HUFF_GREEN]
        if not green.maxLength and green.nodes[0].symbol < LOSSLESS_LITERAL_CODES
        {
            let rgba = (groupData[0].literalTable[0] & 0xFFFF00FF) | (green.nodes[0].symbol << 8)
            let data = cast([*] u32, output)
            data[0] = rgba
            losslessCopyRun(data + 1, 1, pixelCount - 1)
            return
        }
    }

    if pixelCount >= 16 and losslessDecodeUniformByteGroups(reader, groups.toSlice(), cast([*] u32, output), pixelCount)
    {
        return
    }

    if palette and expanded and not colorCacheBits and losslessConstantSecondaryChannels(groupData)
    {
        if not huffmanBits
        {
            try losslessDecodeIndexedLiterals(reader, groupData, palette, width, output, byteCount)
            deref expanded = true
            return
        }

        var compatible = true
        for groupIndex in 1 until groups.count
        {
            if not losslessConstantSecondaryChannels(groupData + groupIndex)
            {
                compatible = false
                break
            }
        }

        if compatible
        {
            try losslessDecodeIndexedGroups(reader, groups.toSlice(), palette, width, output, byteCount, huffmanBits, huffmanPixels.storage())
            deref expanded = true
            return
        }
    }

    if topLevel and
       not colorCacheBits and
       groups.count == 1 and
       pixelCount >= 65_536 and
       groupData.trees[LOSSLESS_HUFF_ALPHA].maxLength and
       groupData.literalTable.isEmpty() and
       try losslessDecodeGreenRedLiterals(reader, groupData, width, output, byteCount)
    {
        return
    }

    if huffmanBits >= 4 and
       not colorCacheBits and
       groups.count <= LOSSLESS_MAX_BYTE_LAYOUT_GROUPS and
       pixelCount / 4096 >= groups.count and
       try losslessDecodeMixedByteGroups(reader, groups.toSlice(), width, output, byteCount, huffmanBits, huffmanPixels.storage())
    {
        return
    }

    if topLevel and
       not huffmanBits and
       not colorCacheBits and
       pixelCount >= 65_536 and
       losslessUniformByteTree(ref groupData.trees[LOSSLESS_HUFF_RED]) and
       losslessUniformByteTree(ref groupData.trees[LOSSLESS_HUFF_BLUE]) and
       losslessHasShortGreenPrefix(ref groupData.trees[LOSSLESS_HUFF_GREEN])
    {
        let alpha = ref groupData.trees[LOSSLESS_HUFF_ALPHA]
        if losslessUniformByteTree(alpha)
        {
            try losslessDecodeShortGreenLiterals!{4}(reader, groupData, width, output, byteCount, 0)
            return
        }

        if not alpha.maxLength
        {
            try losslessDecodeShortGreenLiterals!{3}(reader, groupData, width, output, byteCount, alpha.nodes[0].symbol << 24)
            return
        }
    }

    let huffmanData = huffmanBits ? cast([*] u8, huffmanPixels.storage()) : null

    var offset, cachedOffset: u64
    var x, y: s32
    while offset < byteCount
    {
        var group   = groupData
        var spanEnd = byteCount
        var endX: s32
        if huffmanBits
        {
            let mapData    = cast([*] const u8, unwrap huffmanData)
            let groupIndex = try losslessHuffmanGroupIndex(mapData, tilesPerRow, x, y, huffmanBits, groups.count)
            group = groupData + groupIndex

            // Huffman groups are constant until the next tile or row boundary.
            endX    = Math.min((x | huffmanMask) + 1, width)
            spanEnd = offset + cast(u64, (endX - x)) * 4
        }

        while offset < spanEnd
        {
            var green = try group.trees[LOSSLESS_HUFF_GREEN].next!{true}(reader)
            switch
            {
            case green < LOSSLESS_LITERAL_CODES:
                cast([*] u32, output + offset)[0] = try group.readLiteral(reader, green)
                offset += 4

            case green < LOSSLESS_LITERAL_CODES + LOSSLESS_LENGTH_CODES:
                offset += try losslessCopyBackReference(reader, group, green, width, output, offset, byteCount)

            default:
                using Math.Simd

                const RgbaToArgb = cast(U8x16, [2_u8, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15])
                let multiplier = splat(LOSSLESS_COLOR_CACHE_MULTIPLIER)
                while offset - cachedOffset >= 16
                {
                    let rgba   = load(output + cachedOffset)
                    let argb   = cast #bit(U32x4, shuffle(rgba, RgbaToArgb))
                    let hashes = (argb * multiplier) >> colorCacheShift
                    let colors = cast #bit(U32x4, rgba)

                    // Preserve insertion order for lanes that hash to the same slot.
                    colorCache[hashes[0]] = colors[0]
                    colorCache[hashes[1]] = colors[1]
                    colorCache[hashes[2]] = colors[2]
                    colorCache[hashes[3]] = colors[3]
                    cachedOffset += 16
                }

                while cachedOffset < offset
                {
                    let rgba = cast([*] const u32, output + cachedOffset)[0]

                    // The WebP hash uses ARGB, while the decoded pixels are stored as RGBA.
                    let argb = (rgba & 0xFF00FF00_u32) | ((rgba & 0xFF) << 16) | ((rgba >> 16) & 0xFF)
                    colorCache[(argb * #wrap LOSSLESS_COLOR_CACHE_MULTIPLIER) >> colorCacheShift] = rgba
                    cachedOffset += 4
                }

                green -= LOSSLESS_LITERAL_CODES + LOSSLESS_LENGTH_CODES
                if green >= colorCache.count
                {
                    fail InvalidFormatError{"WebP lossless color-cache index is out of range"}
                }

                cast([*] u32, output + offset)[0] = colorCache[green]
                offset += 4
            }
        }

        if huffmanBits
        {
            // A match can cross one or more group boundaries.
            x = endX + cast(s32, ((offset - spanEnd) >> 2))
            while x >= width
            {
                x -= width
                y += 1
            }
        }
    }
}

func losslessWrap8(value: s32)->u8 => cast(u8, (value & 0xFF))

#[Swag.Inline]
private func losslessAverageDown(a, b: Math.Simd.U8x16)->Math.Simd.U8x16
{
    using Math.Simd
    return average(a, b) - ((a ^ b) & splat(1_u8))
}

// Predicts the pixels of row `y` from column `first` until column `last`.
//
// The row above must be complete through column `last`.
func losslessPredictSpan(transform: *const LosslessTransform, data: [*] u32, y, first, last: s32)
{
    using Math.Simd

    // The low seven bits of each channel add without carrying into the next channel.
    #[Swag.Inline]
    func addPixel(destination: [*] u32, prediction: u32)
    {
        let value = destination[0]
        let low   = (value & 0x7F7F7F7F_u32) + (prediction & 0x7F7F7F7F_u32)
        destination[0] = low ^ ((value ^ prediction) & 0x80808080_u32)
    }

    #[Swag.Inline]
    func averagePixel(a, b: u32)->u32 => (a & b) + (((a ^ b) & 0xFEFEFEFE_u32) >> 1)

    func addFromLeft(row: [*] u32, start, end: s32)
    {
        var column = start
        if end - start >= 4
        {
            let zero  = splat(0_u8)
            var carry = row[start - 1]
            while end - column >= 4
            {
                // Two shifts accumulate four residuals independently in every channel.
                let residual = cast #bit(U8x16, load(row + column))
                let pairs    = residual + align(zero, residual, 12)
                let sums     = pairs + align(zero, pairs, 8)
                let pixels   = cast #bit(U32x4, (sums + cast #bit(U8x16, splat(carry))))
                store(row + column, pixels)
                carry  = pixels[3]
                column += 4
            }
        }

        for x in column until end
        {
            addPixel(row + x, row[x - 1])
        }
    }

    func addSpan(destination: [*] u32, prediction: [*] const u32, count: s32)
    {
        var i: s32
        while count - i >= 4
        {
            let residual = cast #bit(U8x16, load(destination + i))
            let above    = cast #bit(U8x16, load(prediction + i))
            store(destination + i, cast #bit(U32x4, (residual + above)))
            i += 4
        }

        for j in i until count
        {
            addPixel(destination + j, prediction[j])
        }
    }

    func addAverages(destination: [*] u32, left, right: [*] const u32, count: s32)
    {
        var x: s32
        while count - x >= 4
        {
            let a        = cast #bit(U8x16, load(left + x))
            let b        = cast #bit(U8x16, load(right + x))
            let residual = cast #bit(U8x16, load(destination + x))
            store(destination + x, cast #bit(U32x4, (residual + losslessAverageDown(a, b))))
            x += 4
        }

        for i in x until count
        {
            addPixel(destination + i, averagePixel(left[i], right[i]))
        }
    }

    func addColor(row: [*] u32, first, last: s32, color: u32)
    {
        let value = cast #bit(U8x16, splat(color))
        var x     = first
        while last - x >= 4
        {
            let residual = cast #bit(U8x16, load(row + x))
            store(row + x, cast #bit(U32x4, (residual + value)))
            x += 4
        }

        for i in x until last
        {
            addPixel(row + i, color)
        }
    }

    func addSelected(row: [*] u32, top: [*] const u32, first, last: s32)
    {
        var left   = cast #bit(U8x16, splat(row[first - 1]))
        var corner = cast #bit(U8x16, splat(top[first - 1]))
        for x in first until last
        {
            let above    = cast #bit(U8x16, splat(top[x]))
            let residual = cast #bit(U8x16, splat(row[x]))

            // The low half contains two copies of the four channel differences.
            let aboveDistance = absoluteDifferences(corner, above)[0]
            let leftDistance  = absoluteDifferences(corner, left)[0]
            left = residual + (aboveDistance < leftDistance ? left : above)
            storeLow4(cast([*] u8, row + x), left)
            corner = above
        }
    }

    func addGradient!{HALF: bool}(row: [*] u32, top: [*] const u32, first, last: s32)
    {
        #[Swag.Inline]
        func halve(value: U8x16)->U8x16
        {
            let even = value & splat(0xFE_u8)
            return cast #bit(U8x16, (cast #bit(U16x8, even) >> 1))
        }

        var left   = cast #bit(U8x16, splat(row[first - 1]))
        var corner = cast #bit(U8x16, splat(top[first - 1]))
        for x in first until last
        {
            let above    = cast #bit(U8x16, splat(top[x]))
            let residual = cast #bit(U8x16, splat(row[x]))
            #static if HALF
            {
                // Halve the magnitude before applying its sign, matching signed division.
                let mean     = losslessAverageDown(left, above)
                let increase = halve(subSaturating(mean, corner))
                let decrease = halve(subSaturating(corner, mean))
                left = residual + addSaturating(subSaturating(mean, decrease), increase)
            }
            else
            {
                // At most one direction is nonzero in a channel, so saturation clips once.
                let increase = subSaturating(above, corner)
                let decrease = subSaturating(corner, above)
                left = residual + addSaturating(subSaturating(left, decrease), increase)
            }

            storeLow4(cast([*] u8, row + x), left)
            corner = above
        }
    }

    let width = transform.oldWidth
    let row   = data + cast(u64, y) * cast(u64, width)
    var x     = Math.max(first, 1)
    if y == 0
    {
        if first == 0
        {
            addPixel(row, 0xFF000000)
        }

        addFromLeft(row, x, last)
        return
    }

    let top = row - width
    if first == 0
    {
        addPixel(row, top[0])
    }

    let tilesPerRow = losslessTileCount(width, transform.bits)
    let parameters  = transform.pixels.storage() + cast(u64, 4 * (y >> transform.bits) * tilesPerRow)
    while x < last
    {
        let tile = x >> transform.bits
        let endX = Math.min(last, (tile + 1) << transform.bits)
        switch parameters[4 * cast(u64, tile) + 1] & 0x0F
        {
        case 0:
            addColor(row, x, endX, 0xFF000000)

        case 1:
            addFromLeft(row, x, endX)

        case 2:
            addSpan(row + x, top + x, endX - x)

        case 3:
            addSpan(row + x, top + x + 1, endX - x)

        case 4:
            addSpan(row + x, top + x - 1, endX - x)

        case 5:
            for column in x until endX
            {
                addPixel(row + column, averagePixel(averagePixel(row[column - 1], top[column + 1]), top[column]))
            }

        case 6:
            for column in x until endX
            {
                addPixel(row + column, averagePixel(row[column - 1], top[column - 1]))
            }

        case 7:
            for column in x until endX
            {
                addPixel(row + column, averagePixel(row[column - 1], top[column]))
            }

        case 8:
            addAverages(row + x, top + x - 1, top + x, endX - x)

        case 9:
            addAverages(row + x, top + x, top + x + 1, endX - x)

        case 10:
            for column in x until endX
            {
                addPixel(row + column, averagePixel(averagePixel(row[column - 1], top[column - 1]), averagePixel(top[column], top[column + 1])))
            }

        case 11:
            addSelected(row, top, x, endX)

        case 12:
            addGradient!{false}(row, top, x, endX)

        case 13:
            addGradient!{true}(row, top, x, endX)
        }

        x = endX
    }
}

func losslessInverseCrossColorRows(transform: *const LosslessTransform, rows: [..] u8, firstRow: s32)
{
    using Math.Simd

    const GreenSamples = cast(U8x16, [0x80_u8, 1, 0x80, 1, 0x80, 5, 0x80, 5, 0x80, 9, 0x80, 9, 0x80, 13, 0x80, 13])
    const RedSamples   = cast(U8x16, [0x80_u8, 0, 0x80, 0, 0x80, 4, 0x80, 4, 0x80, 8, 0x80, 8, 0x80, 12, 0x80, 12])
    const GreenAlpha   = cast(U8x16, [0_u8, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255])

    #[Swag.Inline]
    func multipliers(red, blue: s32)->S16x8
    {
        // Samples occupy the high byte of each signed lane. Shifting factors by three makes
        // the signed high product equal to (sample * factor) >> 5.
        let redLanes  = cast #bit(U16x8, splat(cast(s16, red * 8)))
        let blueLanes = cast #bit(U16x8, splat(cast(s16, blue * 8)))
        return cast #bit(S16x8, interleaveLow(redLanes, blueLanes))
    }

    let width        = transform.oldWidth
    let tileWidth    = 1_s32 << transform.bits
    let tilesPerRow  = losslessTileCount(width, transform.bits)
    let coefficients = transform.pixels.storage()
    for index in cast(s32, rows.count / (cast(u64, width) * 4))
    {
        let y       = firstRow + index
        let row     = rows.buffer + cast(u64, index) * cast(u64, width) * 4
        let tileRow = coefficients + cast(u64, ((y >> transform.bits) * tilesPerRow)) * 4
        for tile in tilesPerRow
        {
            let color        = tileRow + cast(u64, tile) * 4
            let redToBlue    = cast(s32, cast #bit(s8, color[0]))
            let greenToBlue  = cast(s32, cast #bit(s8, color[1]))
            let greenToRed   = cast(s32, cast #bit(s8, color[2]))
            let greenFactors = multipliers(greenToRed, greenToBlue)
            let redFactors   = multipliers(0, redToBlue)
            var x            = tile * tileWidth
            let end          = Math.min(x + tileWidth, width)
            var target       = row + cast(u64, x) * 4
            while end - x >= 4
            {
                let input     = load(target)
                let green     = cast #bit(S16x8, shuffle(input, GreenSamples))
                let corrected = input + cast #bit(U8x16, mulHigh(green, greenFactors))
                let red       = cast #bit(S16x8, shuffle(corrected, RedSamples))
                let output    = corrected + cast #bit(U8x16, mulHigh(red, redFactors))
                store(target, (output & ~GreenAlpha) | (input & GreenAlpha))
                target += 16
                x      += 4
            }

            for end - x
            {
                let green = cast(s32, cast #bit(s8, target[1]))
                let red   = cast(s32, target[0]) + ((greenToRed * green) >> 5)
                let blue  = cast(s32, target[2]) + ((greenToBlue * green) >> 5) + ((redToBlue * cast(s32, cast #bit(s8, losslessWrap8(red)))) >> 5)
                target[0] = losslessWrap8(red)
                target[2] = losslessWrap8(blue)
                target    += 4
            }
        }
    }
}

#[Swag.Inline]
private func losslessAddGreen(rgba: Math.Simd.U8x16)->Math.Simd.U8x16
{
    using Math.Simd

    const Green = cast(U8x16, [1_u8, 0x80, 1, 0x80, 5, 0x80, 5, 0x80, 9, 0x80, 9, 0x80, 13, 0x80, 13, 0x80])
    return rgba + shuffle(rgba, Green)
}

#[Swag.Inline]
private func losslessAddGreen(rgba: u32)->u32
{
    let green  = (rgba >> 8) & 0xFF
    let colors = (rgba & 0x00FF00FF) + (green | (green << 16))
    return (colors & 0x00FF00FF) | (rgba & 0xFF00FF00)
}

func losslessInverseSubtractGreenSpan(data: [*] u8, byteCount: u64)
{
    using Math.Simd

    var offset: u64
    while byteCount - offset >= 16
    {
        store(data + offset, losslessAddGreen(load(data + offset)))
        offset += 16
    }

    while offset < byteCount
    {
        let pixel = cast([*] u32, data + offset)
        pixel[0] = losslessAddGreen(pixel[0])
        offset   += 4
    }
}

func losslessInverseColorIndexing(transform: *LosslessTransform, pixels: *Array!{u8}, height: s32, bottomUp: bool)
{
    using Math.Simd

    let data    = cast([*] u32, pixels.storage())
    let palette = cast([*] const u32, transform.pixels.storage())
    if transform.bits == 0
    {
        for i in pixels.count / 4
        {
            data[i] = palette[(data[i] >> 8) & 0xFF]
        }

        return
    }

    let width        = transform.oldWidth
    let packedWidth  = losslessTileCount(width, transform.bits)
    let groupSize    = 1_s32 << transform.bits
    let bitsPerPixel = 8_u32 >> transform.bits
    let valueMask    = (1_u32 << bitsPerPixel) - 1
    let byteCount    = 4_u64 * cast(u64, width) * cast(u64, height)
    var decoded: Array!{u8}
    decoded.grow(byteCount)
    decoded.count = byteCount
    let target = cast([*] u32, decoded.storage())

    let usePairs = transform.bits < 3 and width >= 8 and byteCount >= 32768
    var pairs: [256] u64
    if usePairs
    {
        // Each lookup expands two adjacent indices to an RGBA pixel pair.
        for index in 1_u32 << (bitsPerPixel * 2)
        {
            let first  = cast(u64, palette[index & valueMask])
            let second = cast(u64, palette[index >> bitsPerPixel])
            pairs[index] = first | (second << 32)
        }
    }

    let zero     = splat(0_u32)
    let first    = splat(palette[0])
    let second   = splat(palette[1])
    let lowBits  = cast(U32x4, [1_u32, 2, 4, 8])
    let highBits = lowBits << 4
    for y in height
    {
        let input  = data + cast(u64, y) * cast(u64, packedWidth)
        let output = target + cast(u64, (bottomUp ? height - 1 - y : y)) * cast(u64, width)
        var x: s32
        var packedColumn: s32
        if usePairs
        {
            let destination = cast([*] u64, output)
            let count       = width / groupSize
            if transform.bits == 1
            {
                for column in count
                {
                    let packed = (input[column] >> 8) & 0xFF
                    destination[column] = pairs[packed]
                }
            }
            else
            {
                for column in count
                {
                    let packed = (input[column] >> 8) & 0xFF
                    destination[column * 2]     = pairs[packed & 0xF]
                    destination[column * 2 + 1] = pairs[packed >> 4]
                }
            }

            x = count * groupSize
            packedColumn = count
        }
        else if transform.bits == 3
        {
            // Expand each green byte to eight consecutive entries of the two-color palette.
            while width - x >= 8
            {
                let selector = splat((input[packedColumn] >> 8) & 0xFF)
                store(output + x, select((selector & lowBits) != zero, second, first))
                store(output + x + 4, select((selector & highBits) != zero, second, first))
                x += 8
                packedColumn += 1
            }
        }

        while x < width
        {
            let count   = Math.min(groupSize, width - x)
            var indices = (input[packedColumn] >> 8) & 0xFF
            for i in count
            {
                output[x + i] = palette[indices & valueMask]
                indices       >>= bitsPerPixel
            }

            x += count
            packedColumn += 1
        }
    }

    swap(pixels, ref decoded)
}

func losslessApplyInverseTransform(transform: *LosslessTransform, pixels: *Array!{u8}, height: s32, bottomUp: bool = false)
{
    switch transform.kind
    {
    case LOSSLESS_TRANSFORM_PREDICTOR:      losslessInversePredictor(transform, pixels, height)
    case LOSSLESS_TRANSFORM_CROSS_COLOR:    losslessInverseCrossColor(transform, pixels, height)
    case LOSSLESS_TRANSFORM_SUBTRACT_GREEN: losslessInverseSubtractGreen(pixels)
    case LOSSLESS_TRANSFORM_COLOR_INDEXING: losslessInverseColorIndexing(transform, pixels, height, bottomUp)
    }
}

private func losslessFlipRows!{ADD_GREEN: bool}(pixels: *Array!{u8}, width, height: s32)
{
    using Math.Simd

    let data  = cast([*] u32, pixels.storage())
    let parts = losslessPartCount(width, height / 2)
    parallel for |data, width, height, parts| part in parts
    {
        for y in losslessPartRow(part, parts, height / 2) until losslessPartRow(part + 1, parts, height / 2)
        {
            let upper = data + cast(u64, y) * cast(u64, width)
            let lower = data + cast(u64, (height - y - 1)) * cast(u64, width)
            var x: s32
            while width - x >= 4
            {
                let top    = load(upper + x)
                let bottom = load(lower + x)
                #static if ADD_GREEN
                {
                    store(upper + x, cast #bit(U32x4, losslessAddGreen(cast #bit(U8x16, bottom))))
                    store(lower + x, cast #bit(U32x4, losslessAddGreen(cast #bit(U8x16, top))))
                }
                else
                {
                    store(upper + x, bottom)
                    store(lower + x, top)
                }

                x += 4
            }

            for column in x until width
            {
                #static if ADD_GREEN
                {
                    let top = upper[column]
                    upper[column] = losslessAddGreen(lower[column])
                    lower[column] = losslessAddGreen(top)
                }
                else
                {
                    swap(ref upper[column], ref lower[column])
                }
            }
        }
    }

    #static if ADD_GREEN
    {
        if height & 1
        {
            let center = data + cast(u64, height >> 1) * cast(u64, width)
            losslessInverseSubtractGreenSpan(cast([*] u8, center), cast(u64, width) * 4)
        }
    }
}

func losslessDecodeStream(reader: *LosslessBitReader, pixels: *Array!{u8}, width, height: s32, bottomUp: bool = false) fail
{
    var transforms:     Array!{LosslessTransform}
    var seenTransforms: [LOSSLESS_TRANSFORM_COUNT] bool
    let originalWidth    = width
    var transformedWidth = originalWidth

    while try reader.read(1)
    {
        if transforms.count == LOSSLESS_TRANSFORM_COUNT
        {
            fail InvalidFormatError{"WebP lossless stream contains too many transforms"}
        }

        transforms.resize(transforms.count + 1)
        let transform = ref transforms[transforms.count - 1]
        transformedWidth = try losslessDecodeTransform(reader, transform, transformedWidth, height)
        if seenTransforms[transform.kind]
        {
            fail InvalidFormatError{"WebP lossless stream repeats a transform"}
        }

        seenTransforms[transform.kind] = true
    }

    var expanded: bool
    var palette:  maybe [*] const u32
    if transforms.count == 1 and
       transforms[0].kind == LOSSLESS_TRANSFORM_COLOR_INDEXING and
       transforms[0].bits == 0
    {
        palette = cast([*] const u32, transforms[0].pixels.storage())
    }

    try losslessDecodePixels(reader, pixels, transformedWidth, height, 0, true, palette, ref expanded)

    let expectedSize = cast(u64, originalWidth) * cast(u64, height) * 4
    var index        = transforms.count - cast(u64, expanded)
    var flipped      = false
    while index
    {
        index -= 1
        let transform = ref transforms[index]

        // The last subtract-green pass can reverse the rows in the same scan.
        if bottomUp and
           not index and
           transform.kind == LOSSLESS_TRANSFORM_SUBTRACT_GREEN and
           pixels.count == expectedSize
        {
            losslessFlipRows!{true}(pixels, originalWidth, height)
            flipped = true
            continue
        }

        flipped = bottomUp and
                  not index and
                  transform.kind == LOSSLESS_TRANSFORM_COLOR_INDEXING and
                  transform.bits != 0
        losslessApplyInverseTransform(transform, pixels, height, flipped)
    }

    if pixels.count != expectedSize
    {
        fail InvalidFormatError{"WebP lossless transforms produce a pixel count different from the image dimensions"}
    }

    if bottomUp and not flipped
    {
        losslessFlipRows!{false}(pixels, originalWidth, height)
    }
}
