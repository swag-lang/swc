#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// Top DICT and Private DICT operators this module reads. The two-byte forms carry
// their escape in the high byte so one number identifies every operator.
const CFF_OP_WEIGHT          = 4_u16
const CFF_OP_FONT_BBOX       = 5_u16
const CFF_OP_CHARSET         = 15_u16
const CFF_OP_ENCODING        = 16_u16
const CFF_OP_CHARSTRINGS     = 17_u16
const CFF_OP_PRIVATE         = 18_u16
const CFF_OP_SUBRS           = 19_u16
const CFF_OP_DEFAULT_WIDTH   = 20_u16
const CFF_OP_NOMINAL_WIDTH   = 21_u16
const CFF2_OP_VSINDEX        = 22_u16
const CFF2_OP_BLEND          = 23_u16
const CFF2_OP_VAR_STORE      = 24_u16
const CFF_OP_FIXED_PITCH     = 0x0C01_u16
const CFF_OP_ITALIC_ANGLE    = 0x0C02_u16
const CFF_OP_UNDERLINE_PLACE = 0x0C03_u16
const CFF_OP_UNDERLINE_WIDTH = 0x0C04_u16
const CFF_OP_CHARSTRING_TYPE = 0x0C06_u16
const CFF_OP_FONT_MATRIX     = 0x0C07_u16
const CFF_OP_ROS             = 0x0C1E_u16
const CFF_OP_FD_ARRAY        = 0x0C24_u16
const CFF_OP_FD_SELECT       = 0x0C25_u16

// Standard SIDs in the predefined Expert and ExpertSubset charsets.
const CffExpertCharset: [166] u16 = [
    0, 1, 229, 230, 231, 232, 233, 234, 235, 236, 237, 238, 13, 14, 15, 99,
    239, 240, 241, 242, 243, 244, 245, 246, 247, 248, 27, 28, 249, 250, 251, 252,
    253, 254, 255, 256, 257, 258, 259, 260, 261, 262, 263, 264, 265, 266, 109, 110,
    267, 268, 269, 270, 271, 272, 273, 274, 275, 276, 277, 278, 279, 280, 281, 282,
    283, 284, 285, 286, 287, 288, 289, 290, 291, 292, 293, 294, 295, 296, 297, 298,
    299, 300, 301, 302, 303, 304, 305, 306, 307, 308, 309, 310, 311, 312, 313, 314,
    315, 316, 317, 318, 158, 155, 163, 319, 320, 321, 322, 323, 324, 325, 326, 150,
    164, 169, 327, 328, 329, 330, 331, 332, 333, 334, 335, 336, 337, 338, 339, 340,
    341, 342, 343, 344, 345, 346, 347, 348, 349, 350, 351, 352, 353, 354, 355, 356,
    357, 358, 359, 360, 361, 362, 363, 364, 365, 366, 367, 368, 369, 370, 371, 372,
    373, 374, 375, 376, 377, 378]

const CffExpertSubsetCharset: [87] u16 = [
    0, 1, 231, 232, 235, 236, 237, 238, 13, 14, 15, 99, 239, 240, 241, 242,
    243, 244, 245, 246, 247, 248, 27, 28, 249, 250, 251, 253, 254, 255, 256, 257,
    258, 259, 260, 261, 262, 263, 264, 265, 266, 109, 110, 267, 268, 269, 270, 272,
    300, 301, 302, 305, 314, 315, 158, 155, 163, 320, 321, 322, 323, 324, 325, 326,
    150, 164, 169, 327, 328, 329, 330, 331, 332, 333, 334, 335, 336, 337, 338, 339,
    340, 341, 342, 343, 344, 345, 346]

// Standard SIDs assigned to the 256 codes in the predefined ExpertEncoding.
const CffExpertEncoding: [256] u16 = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 229, 230, 0, 231, 232, 233, 234, 235, 236, 237, 238, 13, 14, 15, 99,
    239, 240, 241, 242, 243, 244, 245, 246, 247, 248, 27, 28, 249, 250, 251, 252,
    0, 253, 254, 255, 256, 257, 0, 0, 0, 258, 0, 0, 259, 260, 261, 262,
    0, 0, 263, 264, 265, 0, 266, 109, 110, 267, 268, 269, 0, 270, 271, 272,
    273, 274, 275, 276, 277, 278, 279, 280, 281, 282, 283, 284, 285, 286, 287, 288,
    289, 290, 291, 292, 293, 294, 295, 296, 297, 298, 299, 300, 301, 302, 303, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 304, 305, 306, 0, 0, 307, 308, 309, 310, 311, 0, 312, 0, 0, 313,
    0, 0, 314, 315, 0, 0, 316, 317, 318, 0, 0, 0, 158, 155, 163, 319,
    320, 321, 322, 323, 324, 325, 0, 0, 326, 150, 164, 169, 327, 328, 329, 330,
    331, 332, 333, 334, 335, 336, 337, 338, 339, 340, 341, 342, 343, 344, 345, 346,
    347, 348, 349, 350, 351, 352, 353, 354, 355, 356, 357, 358, 359, 360, 361, 362,
    363, 364, 365, 366, 367, 368, 369, 370, 371, 372, 373, 374, 375, 376, 377, 378]

// The places of the packed offsets and of the items of a CFF INDEX, in the bytes of the program.
struct CffIndex
{
    offsets:    u64
    data:       u64
    itemCount:  u32
    offsetSize: u8
    end:        u64     // First byte after the whole structure.
}

impl CffIndex
{
    mtd const count()->u32 => .itemCount

    // Returns one item of the index, or an empty slice for a position it does not hold.
    #[Swag.Inline]
    mtd const item(block: [..] const u8, index: u32)->[..] const u8
        where result from block => .rangeOf(block, index).of(block)

    // Returns the place of one item in the bytes of the program, or an empty one for a position it does not hold.
    mtd const rangeOf(block: [..] const u8, index: u32)->FontRange
    {
        if index >= .itemCount
        {
            return {}
        }

        let entry = .offsets + cast(u64, index) * .offsetSize
        let from  = readPackedOffset(block, entry, .offsetSize)
        let stop  = readPackedOffset(block, entry + .offsetSize, .offsetSize)
        return {.data + from - 1, stop - from}
    }
}

// One operator of a CFF DICT with the operands that preceded it.
struct CffDictOp
{
    op:    u16
    first: u32
    count: u32
}

// A parsed CFF DICT: operators in file order over one shared operand pool.
struct CffDict
{
    ops:      Array!{CffDictOp}
    operands: Array!{f64}
}

impl CffDict
{
    // Decodes into the existing buffers so a series of dictionaries can reuse them.
    #[Swag.Inline]
    mtd decode(data: [..] const u8) fail
        where ends .operands
        where ends .ops
    {
        try .decodeEntries!{false}(data)
    }

    mtd decodeEntries!{cff2: bool}(data: [..] const u8, variations: maybe *const Cff2VariationStore = null, block: [..] const u8 = "") fail
        where ends .operands
        where ends .ops
    {
        .ops.clear()
        .operands.clear()
        var first = 0_u64
        var pos   = 0_u64
        var vsIndex: u32
        var sawIndex, sawBlend: bool

        while pos < data.count
        {
            let b0 = peekU8(data, pos)
            #static if cff2
            {
                if b0 == CFF2_OP_BLEND
                {
                    if not variations
                    {
                        try fault(.BrokenTable)
                    }

                    let depth = try blendCff2Operands(block, unwrap variations, vsIndex, .operands.toSlice()[first to])
                    .operands.resize(first + depth)
                    sawBlend = true
                    pos      += 1
                    continue
                }

                if b0 == CFF2_OP_VSINDEX
                {
                    if not variations or sawIndex or sawBlend or .operands.count - first != 1
                    {
                        try fault(.BrokenTable)
                    }

                    vsIndex  = try cffUInt(.operands[first])
                    sawIndex = true
                    if vsIndex >= variations!.data.count
                    {
                        try fault(.BrokenTable)
                    }
                }
            }

            if b0 <= (cff2 ? 25 : 21)
            {
                var op = cast(u16, b0)
                pos += 1
                if b0 == 12
                {
                    op  = 0x0C00 | cast(u16, (try readU8(data, pos)))
                    pos += 1
                }

                var entry: CffDictOp
                entry.op    = op
                entry.first = cast(u32, first)
                entry.count = cast(u32, .operands.count - first)
                .ops.add(entry)
                first = .operands.count
                continue
            }

            // The value 255 introduces a fixed-point number in a charstring only.
            if b0 == 28
            {
                .operands.add(cast(f64, (try readS16(data, pos + 1))))
                pos += 3
            }
            else if b0 == 29
            {
                .operands.add(cast(f64, (try readS32(data, pos + 1))))
                pos += 5
            }
            else if b0 == 30
            {
                let real = try readCffReal(data, pos + 1)
                .operands.add(real.value)
                pos = real.next
            }
            else if b0 >= 32 and b0 <= 254
            {
                let size = b0 <= 246 ? 1_u64 : 2
                .operands.add(cast(f64, shortCffInteger(b0, size == 1 ? 0 : try readU8(data, pos + 1))))
                pos += size
            }
            else
            {
                try fault(.BrokenTable)
            }

            #static if cff2
            {
                if .operands.count - first > MaxCff2CharstringStack
                {
                    try fault(.StackOverflow)
                }
            }
        }

        #static if cff2
        {
            if .operands.count != first
            {
                try fault(.BrokenTable)
            }
        }

        // Operands without a following operator do not belong to the dictionary.
        .operands.resize(first)
    }

    private mtd const find(op: u16)->maybe *const CffDictOp
    {
        for ref entry in .ops where entry.op == op
        {
            return entry
        }

        return null
    }

    // Returns one operand of an operator, or `fallback` when either is absent.
    mtd const value(op: u16, index: u32, fallback: f64)->f64
    {
        let entry = .find(op)
        return entry and index < entry.count ? .operands[entry.first + index] : fallback
    }

    // Returns one operand that counts or addresses something, which cannot be negative or fractional.
    mtd const unsigned(op: u16, index: u32 = 0, fallback: u32 = 0)->u32 fail =>
        try cffUInt(.value(op, index, cast(f64, fallback)))

    mtd const has(op: u16)->bool => .find(op) != null
}

func cffUInt(value: f64)->u32 fail
{
    if not Math.isFinite(value) or value < 0.0 or value > Swag.U32.Max or Math.floor(value) != value
    {
        try fault(.BrokenTable)
    }

    return cast(u32, value)
}

// Decodes the one- or two-byte integers a DICT and a charstring share.
//
// `first` runs from 32 to 254, and only the values above 246 use `second`.
#[Swag.Inline]
func shortCffInteger(first, second: u8)->s32
{
    let lead = cast(s32, first)
    if lead <= 246
    {
        return lead - 139
    }

    return lead <= 250 ? (lead - 247) * 256 + second + 108 : (251 - lead) * 256 - second - 108
}

enum CffEncoding
{
    Custom
    Standard
    Expert
}

// Width defaults and local subroutines from one Private DICT.
struct CffPrivate
{
    subrs:        CffIndex
    defaultWidth: f64
    nominalWidth: f64
    vsIndex:      u32
}

// A parsed CFF font program, from a bare `Type1C` stream or an OpenType `CFF ` table.
//
// Outlines stay in their Type 2 charstring form and are interpreted on demand; only the
// tables needed to address a glyph — by index, by name, by code, or by CID — are expanded.
struct CffFont
{
    table: FontTable     // Bytes of the whole program.

    charStrings: CffIndex
    globalSubrs: CffIndex
    strings:     CffIndex

    sids: Array!{u32}     // String identifier of the name of each glyph.
    #[Swag.Level("FontPart")]
    nameIndex:     Swag.Once!{NameIndex}
    encoding:      CffEncoding
    codeToGid:     HashTable!{u32, u32}
    cidIsIdentity: bool
    cidCharset:    FontRange
    cidFormat:     u8
    largestCid:    u32
    #[Swag.Level("FontPart")]
    cidIndex: Swag.Once!{CidIndex}

    // A CID-keyed font splits its private data across font dictionaries, one selected
    // per glyph, so the subroutines and width defaults are per dictionary rather than
    // per font.
    isCid:          bool
    isCff2:         bool
    fdSelect:       FontRange
    fdPrivate:      Array!{CffPrivate}
    defaultPrivate: CffPrivate
    charstringType: u32 = 2

    // An explicit CFF2 FontMatrix must agree with the SFNT design units.
    matrixScale: f64
    variations:  Cff2VariationStore

    using header: ProgramHeader
}

// Glyphs of the character identifiers of a CID-keyed font.
struct CidIndex
{
    dense:  Array!{u16}
    sparse: HashTable!{u32, u32}
}

private impl CidIndex
{
    #[Swag.Inline]
    mtd storeRun(first, count, glyph: u32)
    {
        if .dense.isEmpty()
        {
            for index in count
            {
                .sparse[first + index] = glyph + index
            }

            return
        }

        // Short ranges predominate in regional CID fonts. Long ranges
        // can store successive glyph indices a vector at a time.
        let output = .dense.toSlice()[first until first + count]
        var done   = 0_u32
        if count >= 8
        {
            const Consecutive = cast(Math.Simd.U16x8, [0_u16, 1, 2, 3, 4, 5, 6, 7])
            var indices = Consecutive + cast(u16, glyph)
            while count - done >= 8
            {
                Slice.storeAt(output, done, indices)
                indices += 8_u16
                done    += 8
            }
        }

        for index in done until count
        {
            output[index] = cast(u16, glyph + index)
        }
    }

    func build(font: *const CffFont)->CidIndex
    {
        var result: #returntype
        let charset    = font.cidCharset.of(font.block())
        let glyphCount = font.charStrings.count()

        // Use a dense index when it needs at most eight bytes per glyph.
        if font.largestCid < glyphCount * 4
        {
            result.dense.resize(font.largestCid + 1)
        }

        var entry = 0_u64
        if font.cidFormat == 0
        {
            for glyph in 1_u32 until glyphCount
            {
                result.storeRun(readPackedOffset(charset, entry, 2), 1, glyph)
                entry += 2
            }

            return result
        }

        let shortRange = font.cidFormat == 1
        let recordSize = shortRange ? 3_u32 : 4_u32
        var glyph      = 1_u32
        while glyph < glyphCount
        {
            let left  = shortRange ? cast(u32, charset[entry + 2]) : readPackedOffset(charset, entry + 2, 2)
            let count = left + 1
            result.storeRun(readPackedOffset(charset, entry, 2), count, glyph)
            glyph += count
            entry += recordSize
        }

        return result
    }
}

impl CffFont
{
    // Returns the bytes of the whole program.
    #[Swag.Inline]
    mtd const block()->[..] const u8
        where result from me => .table.view()

    // Returns the instructions that draw a glyph.
    #[Swag.Inline]
    mtd const charstring(gid: u32)->[..] const u8
        where result from me => .charStrings.item(.block(), gid)

    mtd const nameCount()->u32 => cast(u32, .sids.count)

    // Returns the name of a glyph, or null when it has none.
    mtd const nameOf(gid: u32)->maybe string
        where result from me => gid < .nameCount() ? cast(maybe string, .nameBytes(.sids[gid])) : null

    mtd glyphIndexByName(name: string)->u32
        where locks FontPart
    {
        let index = .nameIndex.get(func|me|()->NameIndex => NameIndex.build(me.nameCount(), func|me|(gid: u32)->maybe string => me.nameOf(gid)))
        let glyph = index.find(name, func|me|(gid: u32)->maybe string => me.nameOf(gid))
        return glyph == NameIndex.None ? 0 : glyph
    }

    // Returns the local subroutines and width defaults that apply to one glyph.
    mtd const privateFor(gid: u32)->*const CffPrivate
        where result from me
    {
        if .fdPrivate.isEmpty()
        {
            return ref .defaultPrivate
        }

        return ref .fdPrivate[.dictionaryIndex(gid)]
    }

    // Format 0 indexes directly. The others list the glyph each range starts at.
    mtd const dictionaryIndex(gid: u32)->u32
    {
        if .fdSelect.isEmpty() or gid >= .charStrings.count()
        {
            return 0
        }

        let table = .fdSelect.of(.block())
        switch table[0]
        {
        case 0:  return table[1 + gid]
        case 4:  return WideFdSelect.dictionaryOf(table, gid)
        default: return NarrowFdSelect.dictionaryOf(table, gid)
        }
    }

    mtd glyphIndexByCode(code: u32)->u32
        where locks FontPart
    {
        if code > Swag.U8.Max
        {
            return 0
        }

        switch #complete .encoding
        {
        case .Custom:
            return .codeToGid.getOrDefault(code, 0)

        case .Standard:
            let name = standardEncodingName(cast(u8, code))
            return .glyphIndexByName(name)

        case .Expert:
            let sid = CffExpertEncoding[code]
            return sid ? .glyphIndexByName(standardString(sid)) : 0
        }
    }

    mtd glyphIndexByCid(cid: u32)->u32
        where locks FontPart
    {
        if .cidIsIdentity
        {
            return cid < .charStrings.count() ? cid : 0
        }

        if cid > .largestCid or .cidCharset.isEmpty()
        {
            return 0
        }

        let index = .cidIndex.get(func|me|()->CidIndex => CidIndex.build(me))
        return index.dense.isEmpty() ? index.sparse.getOrDefault(cid, 0) : index.dense[cid]
    }

    private mtd const nameBytes(sid: u32)->[..] const u8
        where result from me
    {
        let standard = standardString(sid)
        return standard.count ? standard : .strings.item(.block(), sid - cast(u32, StandardStrings.count))
    }

    private mtd const checkSid(sid: u32) fail
    {
        if not standardString(sid).count and sid - cast(u32, StandardStrings.count) >= .strings.count()
        {
            try fault(.BrokenTable)
        }
    }

    // Returns the name a string identifier selects, from the standard vocabulary or the
    // font's own string INDEX.
    mtd const stringOf(sid: u32)->string fail
        where result from me
    {
        try .checkSid(sid)
        return cast(maybe string, .nameBytes(sid)) orelse ""
    }
}

// The two FDSelect formats made of glyph ranges, which differ only in the width of their fields.
//
// A count of ranges follows the format byte. Each range holds its first glyph and its dictionary,
// and a last glyph index closes the list.
private struct FdSelectRanges!{glyphBytes: u8, dictionaryBytes: u8} {}

private alias NarrowFdSelect = FdSelectRanges!{2, 1}
private alias WideFdSelect   = FdSelectRanges!{4, 2}

private impl FdSelectRanges
{
    const RangeBytes = cast(u64, glyphBytes) + dictionaryBytes

    // Finds the last range that starts at or before the glyph.
    func dictionaryOf(table: [..] const u8, gid: u32)->u32
    {
        let ranges = table[1 + glyphBytes to]
        var first  = 0_u32
        var end    = readPackedOffset(table, 1, glyphBytes)
        while end - first > 1
        {
            let middle = first + (end - first) / 2
            if readPackedOffset(ranges, middle * RangeBytes, glyphBytes) <= gid
            {
                first = middle
            }
            else
            {
                end = middle
            }
        }

        return readPackedOffset(ranges, first * RangeBytes + glyphBytes, dictionaryBytes)
    }

    // Requires ranges that cover every glyph in order and name an existing dictionary.
    func validate(block: [..] const u8, offset: u64, glyphCount: u32, dictionaryCount: u64)->FontRange fail
    {
        let head  = try getSlice(block, offset, 1_u64 + glyphBytes)
        let count = readPackedOffset(head, 1, glyphBytes)
        if not count or count > glyphCount
        {
            try fault(.BrokenTable)
        }

        let table = try getSlice(block, offset, head.count + count * RangeBytes + glyphBytes)
        var range = head.count
        var start = readPackedOffset(table, range, glyphBytes)
        if start
        {
            try fault(.BrokenTable)
        }

        for _ in count
        {
            let end        = readPackedOffset(table, range + RangeBytes, glyphBytes)
            let dictionary = readPackedOffset(table, range + glyphBytes, dictionaryBytes)
            if end <= start or end > glyphCount or dictionary >= dictionaryCount
            {
                try fault(.BrokenTable)
            }

            start = end
            range += RangeBytes
        }

        if start != glyphCount
        {
            try fault(.BrokenTable)
        }

        return {offset, table.count}
    }
}

func clampToS16(value: f64)->s16 => cast(s16, Math.clamp(Math.round(value), cast(f64, Swag.S16.Min), cast(f64, Swag.S16.Max)))

// Answers whether a PostScript weight name describes a bold face.
func isBoldWeightName(weight: string)->bool
{
    switch weight
    {
    case "Bold", "Black", "Heavy", "Semibold", "Demi", "DemiBold": return true
    default: return false
    }
}

// Returns the offset added to a subroutine number before it indexes the subroutine array.
func subrBias(count: u32)->s32
{
    if count < 1240
    {
        return 107
    }

    if count < 33900
    {
        return 1131
    }

    return 32768
}

#[Swag.Inline]
func readCffIndex(block: [..] const u8, offset: u64)->CffIndex fail
{
    return try readCffIndexWithCount!{2}(block, offset)
}

func readCffIndexWithCount!{countSize: u64}(block: [..] const u8, offset: u64)->CffIndex fail
{
    var result: #returntype
    var count:  u32
    #static if countSize == 2
    {
        count = try readU16(block, offset)
    }
    else
    {
        count = try readU32(block, offset)
    }

    if not count
    {
        result.end = offset + countSize
        return result
    }

    let offSize = try readU8(block, offset + countSize)
    if offSize < 1 or offSize > 4
    {
        try fault(.BrokenTable)
    }

    // Offsets are one-based. The last offset gives the end of the data and bounds
    // all the preceding items once the offsets have been checked for monotonicity.
    let table     = offset + countSize + 1
    let offsets   = try getSlice(block, table, (cast(u64, count) + 1) * offSize)
    let dataStart = table + offsets.count
    if readPackedOffset(offsets, 0, offSize) != 1
    {
        try fault(.BrokenTable)
    }

    var lastOffset: u32
    switch offSize
    {
    case 1:  lastOffset = try validatePackedOffsets!{1}(offsets, count)
    case 2:  lastOffset = try validatePackedOffsets!{2}(offsets, count)
    case 3:  lastOffset = try validatePackedOffsets!{3}(offsets, count)
    default: lastOffset = try validatePackedOffsets!{4}(offsets, count)
    }

    let dataLength = cast(u64, lastOffset) - 1
    if dataLength > block.count - dataStart or dataStart + dataLength > Swag.U32.Max
    {
        try fault(.BrokenTable)
    }

    result.offsets    = table
    result.data       = dataStart
    result.itemCount  = count
    result.offsetSize = offSize
    result.end        = dataStart + dataLength
    return result
}

// Decodes the packed decimal form a DICT stores a real number in.
func readCffReal(data: [..] const u8, offset: u64)->struct { value: f64, next: u64 } fail
{
    var result: #returntype

    // Keep f64-significant digits separate from the decimal scale so an exponent can cancel a long fraction.
    var mantissa          = 0.0_f64
    var exponent          = 0
    var decimalExponent   = 0_s64
    var significantDigits = 0_u32
    var negative          = false
    var expNegative       = false
    var inFraction        = false
    var inExponent        = false
    var hasMantissaDigit  = false
    var hasExponentDigit  = false
    var hasDecimalPoint   = false
    var hasSign           = false
    var done              = false
    var pos               = offset

    while not done
    {
        if pos >= data.count
        {
            try fault(.BrokenTable)
        }

        let byte = peekU8(data, pos)
        pos += 1
        for half in 2_u32
        {
            let nibble = half == 0 ? byte >> 4 : byte & 0x0F
            if nibble <= 9
            {
                if inExponent
                {
                    if exponent > (Swag.S32.Max - nibble) / 10
                    {
                        try fault(.BrokenTable)
                    }

                    exponent         = exponent * 10 + nibble
                    hasExponentDigit = true
                }
                else
                {
                    // Digits past the significant ones only move the decimal point.
                    hasMantissaDigit = true
                    let isSignificant = significantDigits < 17
                    if isSignificant == inFraction
                    {
                        decimalExponent += inFraction ? -1 : 1
                    }

                    if isSignificant and (significantDigits or nibble)
                    {
                        mantissa = mantissa * 10.0 + nibble
                        significantDigits += 1
                    }
                }
            }
            else if nibble == 0x0A
            {
                if hasDecimalPoint or inExponent
                {
                    try fault(.BrokenTable)
                }

                inFraction      = true
                hasDecimalPoint = true
            }
            else if nibble == 0x0B or nibble == 0x0C
            {
                if inExponent or not hasMantissaDigit
                {
                    try fault(.BrokenTable)
                }

                inExponent  = true
                expNegative = nibble == 0x0C
            }
            else if nibble == 0x0D
            {
                try fault(.BrokenTable)
            }
            else if nibble == 0x0E
            {
                if hasSign or hasMantissaDigit or hasDecimalPoint or inExponent
                {
                    try fault(.BrokenTable)
                }

                negative = true
                hasSign  = true
            }
            else if nibble == 0x0F
            {
                if not hasMantissaDigit or (inExponent and not hasExponentDigit)
                {
                    try fault(.BrokenTable)
                }

                done = true
                break
            }
        }
    }

    var value = mantissa
    if significantDigits
    {
        decimalExponent += expNegative ? -cast(s64, exponent) : cast(s64, exponent)
        if decimalExponent > 308
        {
            try fault(.BrokenTable)
        }
        else if decimalExponent < -341
        {
            value = 0.0
        }
        else
        {
            // One power of ten would leave the finite range before the scaled value does.
            var remaining = Math.abs(decimalExponent)
            while remaining
            {
                let step  = Math.min(remaining, 300)
                let power = Math.pow(10.0_f64, cast(f64, step))
                value     = decimalExponent > 0 ? value * power : value / power
                remaining -= step
            }
        }
    }

    if not Math.isFinite(value)
    {
        try fault(.BrokenTable)
    }

    result.value = negative ? -value : value
    result.next  = pos
    return result
}

func parseCffDict(data: [..] const u8)->CffDict fail
{
    var result: #returntype
    try result.decode(data)
    return result
}

// Reads the private DICT one font dictionary points at, and the local subroutines it owns.
private func readCffPrivate(block: [..] const u8, dict: *const CffDict, privateDict: *CffDict)->CffPrivate fail
{
    var result: #returntype
    let size   = try dict.unsigned(CFF_OP_PRIVATE)
    let offset = cast(u64, try dict.unsigned(CFF_OP_PRIVATE, 1))
    if not size or not offset
    {
        return result
    }

    try privateDict.decode(try getSlice(block, offset, size))
    result.defaultWidth = privateDict.value(CFF_OP_DEFAULT_WIDTH, 0, 0)
    result.nominalWidth = privateDict.value(CFF_OP_NOMINAL_WIDTH, 0, 0)

    // The subroutine offset is stated relative to the private DICT, not to the file.
    let subrs = try privateDict.unsigned(CFF_OP_SUBRS)
    if subrs
    {
        result.subrs = try readCffIndex(block, offset + subrs)
    }

    return result
}

// Validate the CID coverage at open time. Addressing glyphs by Unicode or by
// index never needs the reverse CID map, so build it only on the first CID lookup.
func readCidCharset(font: *CffFont, offset: u64, glyphCount: u32) fail
{
    let block = font.block()
    if offset <= 2
    {
        font.cidIsIdentity = true
        return
    }

    let format = try readU8(block, offset)
    let start  = offset + 1
    var pos    = start
    var largest, differences: u32

    if format == 0
    {
        let byteCount = cast(u64, glyphCount - 1) * 2
        let records   = try getSlice(block, start, byteCount)
        var entry     = 0_u64
        for glyph in 1_u32 until glyphCount
        {
            let cid = readPackedOffset(records, entry, 2)
            largest     = Math.max(largest, cid)
            differences |= cid ^ glyph
            entry       += 2
        }

        pos += byteCount
    }
    else if format == 1 or format == 2
    {
        let shortRange = format == 1
        let recordSize = shortRange ? 3_u64 : 4_u64
        var glyph      = 1_u32
        #static if Math.nativeToBigEndian(1_u16) != 1
        {
            if shortRange and glyphCount >= 256
            {
                const FirstIds = cast(Math.Simd.U8x16, [1_u8, 0, 128, 128, 4, 3, 128, 128, 7, 6, 128, 128, 10, 9, 128, 128])
                const Rest     = cast(Math.Simd.U8x16, [2_u8, 128, 128, 128, 5, 128, 128, 128, 8, 128, 128, 128, 11, 128, 128, 128])
                let zero = Math.Simd.splat(0_u32)
                var maxima, different: Math.Simd.U32x4
                while glyphCount - glyph >= 4 and block.count - pos >= 16
                {
                    let bytes = Slice.loadAt!{Math.Simd.U8x16}(block, pos)
                    let cids  = cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(bytes, FirstIds))
                    let left  = cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(bytes, Rest))
                    let sizes = left + 1_u32
                    let pairs = sizes + Math.Simd.align(zero, sizes, 12)
                    let sums  = pairs + Math.Simd.align(zero, pairs, 8)
                    if sums[3] > glyphCount - glyph
                    {
                        break
                    }

                    let firstGlyphs = Math.Simd.align(zero, sums, 12) + glyph
                    maxima    = Math.max(maxima, cids + left)
                    different |= firstGlyphs ^ cids
                    glyph     += sums[3]
                    pos       += 12
                }

                largest     = Math.Simd.maximum(maxima)
                differences |= Math.Simd.bitwiseOr(different)
            }
        }

        while glyph < glyphCount
        {
            if recordSize > block.count - pos
            {
                try fault(.BrokenFile)
            }

            let first = readPackedOffset(block, pos, 2)
            let left  = shortRange ? cast(u32, block[pos + 2]) : readPackedOffset(block, pos + 2, 2)
            let count = left + 1
            if count > glyphCount - glyph
            {
                try fault(.BrokenTable)
            }

            if glyph == 1 and first == 1 and count == glyphCount - 1
            {
                font.cidIsIdentity = true
                return
            }

            largest     = Math.max(largest, first + count - 1)
            differences |= first ^ glyph
            glyph       += count
            pos         += recordSize
        }
    }
    else
    {
        try fault(.BrokenTable)
    }

    font.cidIsIdentity = differences == 0
    if not font.cidIsIdentity
    {
        font.cidCharset = {start, pos - start}
        font.cidFormat  = format
        font.largestCid = largest
    }
}

private func readCffCharset(font: *CffFont, offset: u64) fail
{
    let block      = font.block()
    let glyphCount = font.charStrings.count()
    if not glyphCount
    {
        try fault(.BrokenTable)
    }

    // The predefined identity charset needs no per-glyph storage for a CID font.
    if font.isCid
    {
        try readCidCharset(font, offset, glyphCount)
        return
    }

    var charset: Array!{u32}
    let sids = charset.emplaceInitSlice(glyphCount)
    sids[0] = 0

    if offset == 0
    {
        // ISOAdobe numbers its glyphs like the first standard strings.
        if glyphCount > 229
        {
            try fault(.BrokenTable)
        }

        for gid in 1_u32 until glyphCount
        {
            sids[gid] = gid
        }
    }
    else if offset <= 2
    {
        let predefined: [..] const u16 = offset == 1 ? CffExpertCharset : CffExpertSubsetCharset
        if glyphCount > predefined.count
        {
            try fault(.BrokenTable)
        }

        for gid in 1_u32 until glyphCount
        {
            sids[gid] = predefined[gid]
        }
    }
    else
    {
        let format = try readU8(block, offset)
        var pos    = offset + 1
        if format == 0
        {
            let values = try getSlice(block, pos, cast(u64, glyphCount - 1) * 2)
            var entry  = 0_u64
            for gid in 1_u32 until glyphCount
            {
                sids[gid] = Math.readBigEndian!{u16}(values, entry)
                entry     += 2
            }
        }
        else if format == 1 or format == 2
        {
            let rangeSize = format == 1 ? 3_u64 : 4_u64
            let source    = block
            var gid       = 1_u32
            while gid < glyphCount
            {
                // The format byte and each preceding range were already checked.
                if rangeSize > source.count - pos
                {
                    try fault(.BrokenFile)
                }

                let first = readPackedOffset(source, pos, 2)
                let left  = format == 1 ? cast(u32, source[pos + 2]) : readPackedOffset(source, pos + 2, 2)
                let count = left + 1
                if count > glyphCount - gid
                {
                    try fault(.BrokenTable)
                }

                pos += rangeSize
                for offsetInRange in count
                {
                    sids[gid + offsetInRange] = first + offsetInRange
                }

                gid += count
            }
        }
        else
        {
            try fault(.BrokenTable)
        }
    }

    for sid in sids
    {
        try font.checkSid(sid)
    }

    font.sids = #move charset
}

private func readCffEncoding(font: *CffFont, offset: u64) fail
{
    let block = font.block()
    if font.isCid
    {
        return
    }

    // Predefined encodings resolve through the charset on demand.
    if offset <= 1
    {
        font.encoding = offset == 0 ? .Standard : .Expert
        return
    }

    let format = try readU8(block, offset)
    var pos    = offset + 1
    if (format & 0x7F) == 0
    {
        let count = try readU8(block, pos)
        pos += 1
        if cast(u32, count) + 1 > font.charStrings.count()
        {
            try fault(.BrokenTable)
        }

        for i in count
        {
            font.codeToGid[try readU8(block, pos)] = cast(u32, i) + 1
            pos += 1
        }
    }
    else if (format & 0x7F) == 1
    {
        let ranges = try readU8(block, pos)
        pos += 1
        var gid = 1_u32
        for _ in ranges
        {
            let first = cast(u32, try readU8(block, pos))
            let left  = cast(u32, try readU8(block, pos + 1))
            if first + left > Swag.U8.Max
            {
                try fault(.BrokenTable)
            }

            pos += 2
            for k in left + 1
            {
                if gid >= font.charStrings.count()
                {
                    try fault(.BrokenTable)
                }

                font.codeToGid[first + cast(u32, k)] = gid
                gid += 1
            }
        }
    }
    else
    {
        try fault(.BrokenTable)
    }

    if (format & 0x80) != 0
    {
        let supplements = try readU8(block, pos)
        let source: *const CffFont = font
        let nameOf: func||(u32)->maybe string = func|source|(gid: u32)->maybe string => source.nameOf(gid)
        let names       = NameIndex.build(supplements ? font.nameCount() : 0, nameOf)
        pos += 1
        for _ in supplements
        {
            let code = cast(u32, try readU8(block, pos))
            let sid  = cast(u32, try readU16(block, pos + 1))
            pos += 3
            let found = names.find(try font.stringOf(sid), nameOf)
            if found != NameIndex.None
            {
                font.codeToGid[code] = found
            }
        }
    }
}

// Returns the place of the validated FDSelect table.
func readCffFdSelect(font: *const CffFont, offset: u64)->FontRange fail
{
    let block      = font.block()
    let glyphCount = font.charStrings.count()
    let fdCount    = font.fdPrivate.count
    let format     = try readU8(block, offset)
    if format == 0
    {
        let table = try getSlice(block, offset, 1_u64 + glyphCount)
        for fd in table[1 to] where fd >= fdCount
        {
            try fault(.BrokenTable)
        }

        return {offset, table.count}
    }

    if format == 4 and font.isCff2
    {
        return try WideFdSelect.validate(block, offset, glyphCount, fdCount)
    }

    if format != 3
    {
        try fault(.BrokenTable)
    }

    return try NarrowFdSelect.validate(block, offset, glyphCount, fdCount)
}

private func readCffFdArray(font: *CffFont, offset: u64, privateDict: *CffDict) fail
    where ends font.fdPrivate
    where ends privateDict.operands
    where ends privateDict.ops
{
    let block   = font.block()
    let fdArray = try readCffIndex(block, offset)
    var parts: Array!{CffPrivate}
    parts.reserve(fdArray.count())

    var dict: CffDict
    for index in fdArray.count()
    {
        try dict.decode(fdArray.item(block, index))
        parts.add(try readCffPrivate(block, ref dict, privateDict))
    }

    font.fdPrivate = #move parts
}

// Reads a complete CFF program into the form the charstring interpreter addresses.
func parseCffFont(table: FontTable)->CffFont fail
{
    var result: #returntype
    result.table = table
    let block = table.view()

    let headerSize = cast(u64, peekU8(block, 2))
    if headerSize < 4
    {
        try fault(.BrokenTable)
    }

    let names   = try readCffIndex(block, headerSize)
    let topDict = try readCffIndex(block, names.end)
    result.strings     = try readCffIndex(block, topDict.end)
    result.globalSubrs = try readCffIndex(block, result.strings.end)
    if not topDict.count()
    {
        try fault(.BrokenTable)
    }

    let top = try parseCffDict(topDict.item(block, 0))
    result.isCid = top.has(CFF_OP_ROS)
    result.charstringType = try top.unsigned(CFF_OP_CHARSTRING_TYPE, fallback: 2)
    if result.charstringType != 2
    {
        try fault(.Unimplemented)
    }

    result.setMatrixScale(top.value(CFF_OP_FONT_MATRIX, 0, 0.001))
    let charStrings = try top.unsigned(CFF_OP_CHARSTRINGS)
    if not charStrings
    {
        try fault(.BrokenTable)
    }

    result.charStrings = try readCffIndex(block, charStrings)

    result.fontName = String.from(cast(maybe string, names.item(block, 0)))
    result.xMin     = clampToS16(top.value(CFF_OP_FONT_BBOX, 0, 0))
    result.yMin     = clampToS16(top.value(CFF_OP_FONT_BBOX, 1, 0))
    result.xMax     = clampToS16(top.value(CFF_OP_FONT_BBOX, 2, 0))
    result.yMax     = clampToS16(top.value(CFF_OP_FONT_BBOX, 3, 0))
    if result.yMin >= result.yMax
    {
        result.setDefaultBounds()
    }

    result.isFixedPitch = top.value(CFF_OP_FIXED_PITCH, 0, 0) != 0
    result.setItalicAngle(top.value(CFF_OP_ITALIC_ANGLE, 0, 0))
    result.setUnderline(top.value(CFF_OP_UNDERLINE_PLACE, 0, result.defaultUnderlinePlace()),
                        top.value(CFF_OP_UNDERLINE_WIDTH, 0, result.defaultUnderlineWidth()))
    result.bold     = isBoldWeightName(try result.stringOf(try top.unsigned(CFF_OP_WEIGHT)))

    var privateDict: CffDict
    result.defaultPrivate = try readCffPrivate(block, ref top, ref privateDict)

    if result.isCid
    {
        let fdArray = try top.unsigned(CFF_OP_FD_ARRAY)
        if fdArray
        {
            try readCffFdArray(ref result, fdArray, ref privateDict)
        }

        let fdSelect = try top.unsigned(CFF_OP_FD_SELECT)
        if fdSelect
        {
            result.fdSelect = try readCffFdSelect(ref result, fdSelect)
        }
    }

    try readCffCharset(ref result, try top.unsigned(CFF_OP_CHARSET))
    try readCffEncoding(ref result, try top.unsigned(CFF_OP_ENCODING))
    return result
}

func parseCffProgram(table: FontTable, cff2: bool)->CffFont fail =>
    cff2 ? try parseCff2Font(table) : try parseCffFont(table)
