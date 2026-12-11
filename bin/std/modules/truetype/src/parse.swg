using Swag, Core

const NAME_ID_COPYRIGHT          = 0_u16
const NAME_ID_FAMILY             = 1_u16
const NAME_ID_STYLE              = 2_u16
const NAME_ID_UNIQUE_IDENTIFIER  = 3_u16
const NAME_ID_FULL               = 4_u16
const NAME_ID_VERSION            = 5_u16
const NAME_ID_POSTSCRIPT         = 6_u16
const NAME_ID_MANUFACTURER       = 8_u16
const NAME_ID_DESIGNER           = 9_u16
const NAME_ID_DESCRIPTION        = 10_u16
const NAME_ID_LICENSE            = 13_u16
const NAME_ID_LICENSE_URL        = 14_u16
const NAME_ID_TYPOGRAPHIC_FAMILY = 16_u16
const NAME_ID_TYPOGRAPHIC_STYLE  = 17_u16

// What a face is called when its 'name' table declares no record this module can
// read. Both are reported like any other name, so a caller never sees an empty one.
const DEFAULT_FAMILY_NAME = "Unknown"
const DEFAULT_STYLE_NAME  = "Regular"

const MacRomanHigh: [128] u16 = [
    0x00C4, 0x00C5, 0x00C7, 0x00C9, 0x00D1, 0x00D6, 0x00DC, 0x00E1, 0x00E0, 0x00E2, 0x00E4, 0x00E3, 0x00E5, 0x00E7, 0x00E9, 0x00E8,
    0x00EA, 0x00EB, 0x00ED, 0x00EC, 0x00EE, 0x00EF, 0x00F1, 0x00F3, 0x00F2, 0x00F4, 0x00F6, 0x00F5, 0x00FA, 0x00F9, 0x00FB, 0x00FC,
    0x2020, 0x00B0, 0x00A2, 0x00A3, 0x00A7, 0x2022, 0x00B6, 0x00DF, 0x00AE, 0x00A9, 0x2122, 0x00B4, 0x00A8, 0x2260, 0x00C6, 0x00D8,
    0x221E, 0x00B1, 0x2264, 0x2265, 0x00A5, 0x00B5, 0x2202, 0x2211, 0x220F, 0x03C0, 0x222B, 0x00AA, 0x00BA, 0x03A9, 0x00E6, 0x00F8,
    0x00BF, 0x00A1, 0x00AC, 0x221A, 0x0192, 0x2248, 0x2206, 0x00AB, 0x00BB, 0x2026, 0x00A0, 0x00C0, 0x00C3, 0x00D5, 0x0152, 0x0153,
    0x2013, 0x2014, 0x201C, 0x201D, 0x2018, 0x2019, 0x00F7, 0x25CA, 0x00FF, 0x0178, 0x2044, 0x00A4, 0x2039, 0x203A, 0xFB01, 0xFB02,
    0x2021, 0x00B7, 0x201A, 0x201E, 0x2030, 0x00C2, 0x00CA, 0x00C1, 0x00CB, 0x00C8, 0x00CD, 0x00CE, 0x00CF, 0x00CC, 0x00D3, 0x00D4,
    0xF8FF, 0x00D2, 0x00DA, 0x00DB, 0x00D9, 0x0131, 0x02C6, 0x02DC, 0x00AF, 0x02D8, 0x02D9, 0x02DA, 0x00B8, 0x02DD, 0x02DB, 0x02C7]

func scoreNameRecord(platformID, encodingID, languageID: u16)->s32
{
    var score = 0
    if platformID == 3
    {
        score += 40
        if encodingID == 10
        {
            score += 20
        }
        else if encodingID == 1
        {
            score += 15
        }

        if languageID == 0x0409
        {
            score += 10
        }
    }
    else if platformID == 0
    {
        score += 30
    }
    else if platformID == 1
    {
        score += 10
    }

    return score
}

func decodeMacRoman(raw: [..] const u8)->String
{
    var result: #returntype
    for byte in raw
    {
        if byte < 0x80
        {
            result.append(cast(rune, byte))
        }
        else
        {
            result.append(cast(rune, MacRomanHigh[byte - 0x80]))
        }
    }

    return result
}

#[Swag.Propagate]
func decodeNameRecord(nameTable: [..] const u8, stringOffset, recordOffset: u64)->String fail
{
    let platformID = readU16(nameTable, recordOffset + 0)
    let encodingID = readU16(nameTable, recordOffset + 2)
    let length     = readU16(nameTable, recordOffset + 8)
    let offset     = readU16(nameTable, recordOffset + 10)
    let raw        = getSlice(nameTable, stringOffset + offset, length)

    if platformID == 0 or platformID == 3
    {
        if (raw.count & 1) != 0
        {
            fault(0x91)
        }

        if not raw.count
        {
            return {}
        }

        var chars: Array!{u16}
        let count = cast(u32, raw.count / 2)
        let words = chars.emplaceAddress(count)
        var entry = raw.buffer
        for index in count
        {
            words[index] = Math.make16(entry[0], entry[1])
            entry        += 2
        }

        return Utf8.fromUtf16(chars.toSlice())
    }

    if platformID == 1 and encodingID == 0
    {
        return decodeMacRoman(raw)
    }

    return String.from(cast(maybe string, raw))
}

// Decodes the best-scoring record a 'name' table holds for 'nameID', or an empty
// string when it declares none this module can read.
func decodeBestName(nameTable: [..] const u8, nameID: u16)->String fail
{
    var result: #returntype

    let count        = try readU16(nameTable, 2)
    let stringOffset = try readU16(nameTable, 4)
    var bestScore    = -1

    // Every candidate needs its first eight bytes. Only qualifying records need the
    // string length and offset.
    if count
    {
        try assertRange(nameTable, 6, cast(u64, count) * 12 - 4)
    }

    for index in count
    {
        let base  = 6_u64 + cast(u64, index) * 12
        let entry = nameTable.buffer + base
        if Math.make16(entry[6], entry[7]) != nameID
        {
            continue
        }

        let platformID = Math.make16(entry[0], entry[1])
        let encodingID = Math.make16(entry[2], entry[3])
        let languageID = Math.make16(entry[4], entry[5])
        let score      = scoreNameRecord(platformID, encodingID, languageID)
        if score <= bestScore
        {
            continue
        }

        result    = try decodeNameRecord(nameTable, stringOffset, base)
        bestScore = score
    }

    return result
}

func parseNames(faceData: *FaceImpl, fallbackFamilyName: string) fail
{
    let defaultStyle = String.from(DEFAULT_STYLE_NAME)
    let rec = findTable(faceData, TAG_NAME)
    if not rec.tag
    {
        if not fallbackFamilyName.count
        {
            try fault(0x91)
        }

        faceData.face.setNames(String.from(fallbackFamilyName), defaultStyle)
        return
    }

    let nameTable = try getSlice(faceData.fontBytes(), rec.offset, rec.length)

    var familyName = catch decodeBestName(nameTable, NAME_ID_FAMILY) orelse {}
    var styleName  = catch decodeBestName(nameTable, NAME_ID_STYLE) orelse {}
    if familyName.isEmpty()
    {
        familyName = String.from(fallbackFamilyName.count ? fallbackFamilyName : DEFAULT_FAMILY_NAME)
    }

    if styleName.isEmpty()
    {
        styleName = defaultStyle
    }

    faceData.face.setNames(familyName, styleName)

    // The descriptive names only inform a reader, so a record that does not decode leaves its
    // name empty rather than refusing a face that renders perfectly well.
    faceData.face.setDescription(catch decodeBestName(nameTable, NAME_ID_VERSION) orelse {},
                                 catch decodeBestName(nameTable, NAME_ID_DESIGNER) orelse {},
                                 catch decodeBestName(nameTable, NAME_ID_COPYRIGHT) orelse {})
}

func parsePost(faceData: *FaceImpl, allowMissing: bool) fail
{
    let rec = findTable(faceData, TAG_POST)
    if not rec.tag
    {
        if allowMissing
        {
            return
        }

        try fault(0x94)
    }

    let postTable = try getSlice(faceData.fontBytes(), rec.offset, rec.length)
    if postTable.count < 32
    {
        try fault(0x9B)
    }

    let format = try readU32(postTable, 0)
    if format != 0x00010000 and format != 0x00020000 and format != 0x00025000 and format != 0x00030000
    {
        try fault(0x9A)
    }

    faceData.face.setUnderline(try readS16(postTable, 8), try readS16(postTable, 10))
    faceData.face.setItalicAngle(try readS32(postTable, 4))
    faceData.face.setFixedPitch(try readU32(postTable, 12) != 0)
    if format != 0x00030000
    {
        let glyphCount = faceData.face.glyphCount
        faceData.sharedPostNames = try faceData.fontSource.cachedPostNames(postTable, glyphCount, format)
        if not faceData.sharedPostNames
        {
            try parsePostGlyphNames(ref faceData.postNames, glyphCount, postTable, format)
        }
    }
}

// Parse x-height / cap-height from OS/2 (version >= 2). Missing or older tables
// leave them at 0, which disables vertical hinting for that face.
func parseOS2(faceData: *FaceImpl) fail
{
    let rec = findTable(faceData, TAG_OS2)
    if not rec.tag
    {
        return
    }

    let table = try getSlice(faceData.fontBytes(), rec.offset, rec.length)
    if table.count < 4
    {
        return
    }

    let version = try readU16(table, 0)
    if version >= 2 and table.count >= 90
    {
        faceData.xHeight   = try readS16(table, 86)
        faceData.capHeight = try readS16(table, 88)
        faceData.face.setVerticalZones(faceData.xHeight, faceData.capHeight)
    }
}

// Formats 12 and 13 share the packed group layout. Only the glyph calculation differs.
private func validateCMapGroups!{sequential: bool}(subTable: [..] const u8, glyphCount: u32) fail
{
    let groupCount = try readU32(subTable, 12)
    if cast(u64, groupCount) > (subTable.count - 16) / 12
    {
        try fault(0x03)
    }

    var record          = cast([*] const u32, subTable.buffer + 16)
    var previousEndCode = 0_u32
    var checked         = 0_u32
    #static if Math.nativeToBigEndian(1_u32) != 1
    {
        const Previous = cast(Math.Simd.U32x4, [0_u32, 4, 5, 6])
        let unicodeLimit = Swag.vecSplat(0x10FFFF_u32)
        let glyphLimit   = Swag.vecSplat(glyphCount)

        // Four groups fit in three vectors. The overlapping loads also touch the
        // first word of the next group, so reserve it for the scalar tail.
        while groupCount - checked >= 5
        {
            let row0      = Math.Simd.load(record)
            let row1      = Math.Simd.load(record + 3)
            let row2      = Math.Simd.load(record + 6)
            let row3      = Math.Simd.load(record + 9)
            let low0      = cast #bit(Math.Simd.U64x2, Swag.vecInterleaveLo(row0, row1))
            let low1      = cast #bit(Math.Simd.U64x2, Swag.vecInterleaveLo(row2, row3))
            let high0     = cast #bit(Math.Simd.U64x2, Swag.vecInterleaveHi(row0, row1))
            let high1     = cast #bit(Math.Simd.U64x2, Swag.vecInterleaveHi(row2, row3))
            let starts    = Math.byteSwap(cast #bit(Math.Simd.U32x4, Swag.vecInterleaveLo(low0, low1)))
            let ends      = Math.byteSwap(cast #bit(Math.Simd.U32x4, Swag.vecInterleaveHi(low0, low1)))
            let glyphs    = Math.byteSwap(cast #bit(Math.Simd.U32x4, Swag.vecInterleaveLo(high0, high1)))
            let prior     = Math.Simd.permute2(Swag.vecSplat(previousEndCode), ends, Previous)
            let orderMask = Swag.vecMask(starts <= prior) & (checked ? 15_u32 : 14_u32)
            if orderMask or Swag.vecMask((starts > ends) | (ends > unicodeLimit))
            {
                try fault(0x03)
            }

            #static if sequential
            {
                if Swag.vecMask(glyphs >= glyphLimit) or Swag.vecMask(ends - starts >= glyphLimit - glyphs)
                {
                    try fault(0x03)
                }
            }
            else
            {
                if Swag.vecMask((glyphs >= glyphLimit) & (glyphs != Swag.vecSplat(0_u32)))
                {
                    try fault(0x03)
                }
            }

            previousEndCode = ends[3]
            record          += 12
            checked         += 4
        }
    }

    for index in checked until groupCount
    {
        let startCode  = Math.bigEndianToNative(record[0])
        let endCode    = Math.bigEndianToNative(record[1])
        let startGlyph = Math.bigEndianToNative(record[2])
        if startCode > endCode or endCode > 0x10FFFF or (index and startCode <= previousEndCode)
        {
            try fault(0x03)
        }

        #static if sequential
        {
            if cast(u64, startGlyph) + (endCode - startCode) >= glyphCount
            {
                try fault(0x03)
            }
        }
        else
        {
            if startGlyph and startGlyph >= glyphCount
            {
                try fault(0x03)
            }
        }

        previousEndCode = endCode
        record += 3
    }
}

struct CMapSelection
{
    base:       maybe [..] const u8
    variation:  maybe [..] const u8
    format:     u16
    platformID: u16
    encodingID: u16
}

func selectCMap(cmapTable: [..] const u8, glyphCount: u32)->CMapSelection fail
{
    let count = try readU16(cmapTable, 2)

    var result: #returntype
    var bestScore = -1
    var validatedGroupOffset = Swag.U64.Max

    for index in count
    {
        let base       = 4_u64 + cast(u64, index) * 8
        let platformID = try readU16(cmapTable, base + 0)
        let encodingID = try readU16(cmapTable, base + 2)
        let offset     = try readU32(cmapTable, base + 4)
        try assertRange(cmapTable, offset, 0)
        let remaining = try getSlice(cmapTable, offset, cmapTable.count - offset)
        let format    = try readU16(remaining, 0)

        // Each subtable format declares its own extent. Keep lookups inside that
        // extent rather than letting a truncated map consume the next subtable.
        var subTableLength = 0_u64
        var minimumLength  = 0_u64
        switch format
        {
        case 0:
            subTableLength = try readU16(remaining, 2)
            minimumLength  = 262

        case 4:
            subTableLength = try readU16(remaining, 2)
            minimumLength  = 18

        case 6:
            subTableLength = try readU16(remaining, 2)
            minimumLength  = 10

        case 8:
            subTableLength = try readU32(remaining, 4)
            minimumLength  = 8208

        case 10:
            subTableLength = try readU32(remaining, 4)
            minimumLength  = 20

        case 12, 13:
            if try readU16(remaining, 2) != 0
            {
                try fault(0x03)
            }

            subTableLength = try readU32(remaining, 4)
            minimumLength  = 16

        case 14:
            subTableLength = try readU32(remaining, 2)
            minimumLength  = 10

        default:
            continue
        }

        if subTableLength < minimumLength
        {
            try fault(0x03)
        }

        let subTable = try getSlice(remaining, 0, subTableLength)

        if format == 10
        {
            let charCount = try readU32(subTable, 16)
            if cast(u64, charCount) > (subTable.count - 20) / 2
            {
                try fault(0x03)
            }
        }

        if format == 4
        {
            let segCountX2 = try readU16(subTable, 6)
            if not segCountX2 or (segCountX2 & 1) != 0
            {
                try fault(0x03)

                // Four parallel arrays each contain segCount 16-bit entries, with
                // the fixed header and reservedPad taking 16 bytes in total.
            }

            let requiredLength = 16_u64 + cast(u64, segCountX2) * 4
            if subTable.count < requiredLength
            {
                try fault(0x03)
            }
        }

        if format == 6
        {
            let entryCount = try readU16(subTable, 8)
            if cast(u64, entryCount) > (subTable.count - 10) / 2
            {
                try fault(0x03)
            }
        }

        if format == 8
        {
            let groupCount = try readU32(subTable, 8204)
            if cast(u64, groupCount) > (subTable.count - 8208) / 12
            {
                try fault(0x03)
            }

            var previousEndCode = 0_u32
            var hasPrevious     = false
            for index in groupCount
            {
                let base        = 8208_u64 + cast(u64, index) * 12
                let startCode   = try readU32(subTable, base)
                let endCode     = try readU32(subTable, base + 4)
                let startGlyph  = try readU32(subTable, base + 8)
                let startsInBmp = startCode <= 0xFFFF
                let endsInBmp   = endCode <= 0xFFFF

                if startCode > endCode or
                   (hasPrevious and startCode <= previousEndCode) or
                   startsInBmp != endsInBmp
                {
                    try fault(0x03)
                }

                if startsInBmp
                {
                    if startCode <= 0xDFFF and endCode >= 0xD800
                    {
                        try fault(0x03)
                    }
                }
                else
                {
                    let startHigh = startCode >> 16
                    let endHigh   = endCode >> 16
                    let startLow  = startCode & 0xFFFF
                    let endLow    = endCode & 0xFFFF
                    if startHigh < 0xD800 or
                       startHigh > 0xDBFF or
                       endHigh < 0xD800 or
                       endHigh > 0xDBFF or
                       startLow < 0xDC00 or
                       startLow > 0xDFFF or
                       endLow < 0xDC00 or
                       endLow > 0xDFFF
                    {
                        try fault(0x03)
                    }
                }

                let lastGlyph = cast(u64, startGlyph) + cast(u64, endCode - startCode)
                if lastGlyph >= glyphCount
                {
                    try fault(0x03)
                }

                previousEndCode = endCode
                hasPrevious     = true
            }
        }

        if format == 14
        {
            let recordCount        = try readU32(subTable, 6)
            let selectorRecordsEnd = 10_u64 + cast(u64, recordCount) * 11
            if selectorRecordsEnd > subTable.count
            {
                try fault(0x03)
            }

            var previousSelector = 0_u32
            for index in recordCount
            {
                let record   = 10_u64 + cast(u64, index) * 11
                let selector = try readU24(subTable, record)
                if index and selector <= previousSelector
                {
                    try fault(0x03)
                }

                previousSelector = selector
                for listIndex in 2
                {
                    let offsetField = record + 3 + cast(u64, listIndex) * 4
                    let listOffset  = cast(u64, try readU32(subTable, offsetField))
                    if not listOffset
                    {
                        continue
                    }

                    if listOffset < selectorRecordsEnd
                    {
                        try fault(0x03)
                    }

                    try assertRange(subTable, listOffset, 4)
                    let valueCount   = try readU32(subTable, listOffset)
                    let recordSize   = listIndex == 0 ? 4_u64 : 5_u64
                    let recordsStart = listOffset + 4
                    if cast(u64, valueCount) > (subTable.count - recordsStart) / recordSize
                    {
                        try fault(0x03)
                    }
                }
            }
        }

        // Different platform records can point at the same grouped map.
        if (format == 12 or format == 13) and validatedGroupOffset != offset
        {
            if format == 12
            {
                try validateCMapGroups!{true}(subTable, glyphCount)
            }
            else
            {
                try validateCMapGroups!{false}(subTable, glyphCount)
            }

            validatedGroupOffset = offset
        }

        // Variation sequences supplement the selected map rather than compete with
        // it: they resolve a base character already mapped elsewhere.
        if format == 14
        {
            result.variation = subTable
            continue
        }

        let formatScore = scoreCMapFormat(format)

        let score = formatScore + scoreNameRecord(platformID, encodingID, 0)
        if score > bestScore
        {
            bestScore         = score
            result.base       = subTable
            result.format     = format
            result.platformID = platformID
            result.encodingID = encodingID
        }
    }

    return result
}

// Selects the richest character map. Rendering-only subsets may omit a base map
// because their caller addresses glyphs by index or through its own encoding.
func parseCMap(faceData: *FaceImpl, allowMissing: bool) fail
{
    let record = findTable(faceData, TAG_CMAP)
    if not record.tag
    {
        if allowMissing
        {
            return
        }

        try fault(0x92)
    }

    let cmapTable = try getSlice(faceData.fontBytes(), record.offset, record.length)
    let selection = try faceData.fontSource.cachedCMap(cmapTable, faceData.face.glyphCount)
    faceData.variationCMap = selection.variation
    if let base = selection.base
    {
        faceData.chosenCMap = base
        faceData.cmapFormat = selection.format
        faceData.hasCMap    = true
        faceData.face.selectCharMap(selection.platformID, selection.encodingID)
    }
    else if not allowMissing
    {
        try fault(0x96)
    }
}

func parseHorizontalMetrics(faceData: *FaceImpl) fail
{
    let glyphCount      = faceData.face.glyphCount
    let longMetricCount = cast(u32, faceData.numLongMetrics)
    if not longMetricCount or longMetricCount > glyphCount
    {
        try fault(0x95)
    }

    let hmtx = try getTableSlice(faceData, TAG_HMTX, 0x93)
    let requiredBytes = cast(u64, longMetricCount) * 4 + cast(u64, glyphCount - longMetricCount) * 2
    if hmtx.count < requiredBytes
    {
        try fault(0x95)
    }

    faceData.horizontalMetrics = hmtx
}

// Validates the packed vertical advances and top side bearings.
func buildVerticalGlyphMetrics(faceData: *FaceImpl) fail
{
    let vheaRecord = findTable(faceData, TAG_VHEA)
    let vmtxRecord = findTable(faceData, TAG_VMTX)
    if not vheaRecord.tag and not vmtxRecord.tag
    {
        return
    }

    if not vheaRecord.tag or not vmtxRecord.tag
    {
        try fault(0x98)
    }

    let vhea = try getSlice(faceData.fontBytes(), vheaRecord.offset, vheaRecord.length)
    if vhea.count < 36
    {
        try fault(0x98)
    }

    let longMetricCount = cast(u32, (try readU16(vhea, 34)))
    let glyphCount      = faceData.face.glyphCount
    if not longMetricCount or longMetricCount > glyphCount
    {
        try fault(0x98)
    }

    let vmtx = try getSlice(faceData.fontBytes(), vmtxRecord.offset, vmtxRecord.length)
    let requiredBytes = cast(u64, longMetricCount) * 4 + cast(u64, glyphCount - longMetricCount) * 2
    if vmtx.count < requiredBytes
    {
        try fault(0x98)
    }

    faceData.verticalMetrics = faceData.fontSource.cachedVerticalMetrics(vmtx, glyphCount, longMetricCount)
    if not faceData.verticalMetrics
    {
        let allocator = unwrap Swag.getContext().allocator
        faceData.verticalMetrics     = VerticalMetricTable.create(vmtx, glyphCount, longMetricCount, allocator)
        faceData.ownsVerticalMetrics = true
    }
}

func decodeVerticalMetrics(vmtx: [..] const u8, glyphCount, longMetricCount: u32, allocator: maybe IAllocator = null)->Array!{GlyphVerticalMetrics}
{
    var result: #returntype
    result.allocator = allocator
    let metrics     = result.emplaceAddress(glyphCount)
    var entry       = vmtx.buffer
    var firstScalar = 0_u32
    const SwapWords = cast(Math.Simd.U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])

    // Each long record consists of two contiguous 16-bit values. Convert four records
    // at once when their native layout matches the packed table apart from byte order.
    #static if #sizeof(GlyphVerticalMetrics) == 4 and Math.nativeToBigEndian(1_u16) != 1
    {
        let blocks      = longMetricCount / 4
        var destination = cast([*] u8, metrics)
        for blocks
        {
            Math.Simd.store(destination, Math.Simd.permute(Math.Simd.load(entry), SwapWords))
            destination += 16
            entry       += 16
        }

        firstScalar = blocks * 4
    }

    for index in firstScalar until longMetricCount
    {
        let advance = Math.make16(entry[0], entry[1])
        let bearing = cast #bit(s16, Math.make16(entry[2], entry[3]))
        metrics[index].set(advance, bearing)
        entry += 4
    }

    // Short records reuse the last advance and supply their own top side bearing.
    let lastAdvance = metrics[longMetricCount - 1].advanceHeight
    var firstShort  = longMetricCount
    #static if #sizeof(GlyphVerticalMetrics) == 4 and Math.nativeToBigEndian(1_u16) != 1
    {
        let advances    = Math.Simd.splat(lastAdvance)
        let blocks      = (glyphCount - longMetricCount) / 8
        var destination = cast([*] u16, metrics + longMetricCount)
        for blocks
        {
            let bearings = cast #bit(Math.Simd.U16x8, Math.Simd.permute(Math.Simd.load(entry), SwapWords))
            Math.Simd.store(destination, Swag.vecInterleaveLo(advances, bearings))
            Math.Simd.store(destination + 8, Swag.vecInterleaveHi(advances, bearings))
            destination += 16
            entry       += 16
        }

        firstShort += blocks * 8
    }

    for index in firstShort until glyphCount
    {
        metrics[index].set(lastAdvance, cast #bit(s16, Math.make16(entry[0], entry[1])))
        entry += 2
    }

    return result
}

func validateGlyphEnd(locations: [..] const u8, glyphCount: u32, longFormat: bool)->u64 fail
{
    if longFormat
    {
        return cast(u64, try validatePackedOffsets!{4}(locations.buffer, glyphCount))
    }

    return cast(u64, try validatePackedOffsets!{2}(locations.buffer, glyphCount)) * 2
}

func buildGlyphLocations(faceData: *FaceImpl) fail
{
    if faceData.indexToLocFormat != 0 and faceData.indexToLocFormat != 1
    {
        try fault(0x08)
    }

    let loca       = try getTableSlice(faceData, TAG_LOCA, 0x90)
    let glyf       = try getTableSlice(faceData, TAG_GLYF, 0x8E)
    let glyphCount = faceData.face.glyphCount
    let longFormat = faceData.indexToLocFormat == 1
    let width      = longFormat ? 4_u64 : 2_u64
    let locations  = try getSlice(loca, 0, (cast(u64, glyphCount) + 1) * width)

    let end = try faceData.fontSource.validatedGlyphEnd(locations, glyphCount, longFormat)
    if end > glyf.count
    {
        try fault(0x08)
    }

    faceData.glyphLocations = locations
    faceData.glyphOutlines  = glyf
}

private func keepOrderedKernPairs(faceData: *FaceImpl, pairs: [..] const u8)->bool
{
    var previous = -1_s64
    var values   = 0_u16
    var pair     = pairs.buffer
    let count    = pairs.count / 6
    var checked  = 0_u64

    #static if Math.nativeToBigEndian(1_u16) != 1
    {
        const Keys       = cast(Math.Simd.U8x16, [3_u8, 2, 1, 0, 9, 8, 7, 6, 128, 128, 128, 128, 128, 128, 128, 128])
        const ValueBytes = cast(Math.Simd.U8x16, [0_u8, 0, 0, 0, 255, 255, 0, 0, 0, 0, 255, 255, 0, 0, 0, 0])
        const PriorLanes = cast(Math.Simd.U32x4, [0_u32, 4, 5, 6])
        var packedValues: Math.Simd.U8x16

        // Both loads stay inside five complete records and cover the first four.
        while count - checked >= 5
        {
            let first  = Math.Simd.load(pair)
            let second = Math.Simd.load(pair + 12)
            let low    = cast #bit(Math.Simd.U64x2, Math.Simd.shuffle(first, Keys))
            let high   = cast #bit(Math.Simd.U64x2, Math.Simd.shuffle(second, Keys))
            let keys   = cast #bit(Math.Simd.U32x4, Swag.vecInterleaveLo(low, high))
            let prior  = Math.Simd.permute2(Swag.vecSplat(checked ? cast(u32, previous) : 0_u32), keys, PriorLanes)
            if Swag.vecMask(keys <= prior) & (checked ? 15_u32 : 14_u32)
            {
                return false
            }

            packedValues |= first | second
            previous     = keys[3]
            pair         += 24
            checked      += 4
        }

        if Swag.vecMask((packedValues & ValueBytes) != Swag.vecSplat(0_u8))
        {
            values = 1
        }
    }

    for checked until count
    {
        let key = cast(s64, Math.make32(pair[0], pair[1], pair[2], pair[3]))
        if key <= previous
        {
            return false
        }

        previous = key
        values   |= Math.make16(pair[4], pair[5])
        pair     += 6
    }

    if values
    {
        faceData.kernData = pairs
    }

    return true
}

private func addKernPairs(faceData: *FaceImpl, pairs: [..] const u8)
{
    let count = pairs.count / 6
    faceData.kernPairs.reserve((faceData.kernPairs.count + count) * 2)
    var pair = pairs.buffer
    for count
    {
        let value = cast #bit(s16, Math.make16(pair[4], pair[5]))
        if value
        {
            let key = Math.make32(pair[0], pair[1], pair[2], pair[3])
            faceData.kernPairs.add(key, value)
        }

        pair += 6
    }
}

private func storeKernPairs(faceData: *FaceImpl, pairs: [..] const u8)
{
    if not faceData.kernData and faceData.kernPairs.isEmpty() and keepOrderedKernPairs(faceData, pairs)
    {
        return

        // Preserve the last nonzero value when several records state the same pair.
    }

    if let previous = faceData.kernData
    {
        addKernPairs(faceData, previous)
        faceData.kernData = null
    }

    addKernPairs(faceData, pairs)
}

// Parse the legacy 'kern' table, keeping horizontal format-0 subtables only.
// Missing or unsupported tables simply leave the kerning map empty.
func parseKern(faceData: *FaceImpl) fail
{
    let rec = findTable(faceData, TAG_KERN)
    if not rec.tag
    {
        return
    }

    let table = try getSlice(faceData.fontBytes(), rec.offset, rec.length)
    if table.count < 4
    {
        return
    }

    let nTables = try readU16(table, 2)
    var offset  = 4_u64

    for nTables
    {
        if offset + 6 > table.count
        {
            break
        }

        let length     = try readU16(table, offset + 2)
        let coverage   = try readU16(table, offset + 4)
        let format     = coverage >> 8     // high byte: subtable format
        let horizontal = (coverage & 0x0001) != 0

        // Only horizontal format-0 pair tables; skip minimum/cross-stream variants.
        if format == 0 and horizontal and (coverage & 0x0002) == 0
        {
            // A format-0 subtable needs its 14-byte header before any pair record.
            // Keep the pair scan inside the declared subtable, even when the next
            // subtable (or another table) gives the backing slice more bytes.
            if length == 0
            {
                break
            }

            if length < 14
            {
                offset += length
                continue
            }

            let declaredCount = try readU16(table, offset + 6)
            let pairCount     = Math.min(declaredCount, (length - 14) / 6)
            if pairCount
            {
                let pairs = try getSlice(table, offset + 14, cast(u64, pairCount) * 6)
                storeKernPairs(faceData, pairs)
            }
        }

        if length == 0
        {
            break
        }

        offset += length
    }
}

func lookupLegacyKerning(faceData: *const FaceImpl, key: u32)->s16
{
    if let pairs = faceData.kernData
    {
        var first = 0_u64
        var end   = pairs.count / 6
        while first < end
        {
            let middle = first + (end - first) / 2
            let pair   = pairs.buffer + middle * 6
            let value  = Math.make32(pair[0], pair[1], pair[2], pair[3])
            if key == value
            {
                return cast #bit(s16, Math.make16(pair[4], pair[5]))
            }

            if key < value
            {
                end = middle
            }
            else
            {
                first = middle + 1
            }
        }

        return 0
    }

    return faceData.kernPairs.getOrDefault(key, 0)
}

func initFaceRecords(faceData: *FaceImpl)
{
    faceData.face.initializeRecords()
}

// Rejects an offset table this module cannot read, naming the container it found
// instead of reporting every one of them as an unknown format.
#[Swag.Propagate]
func checkSfntVersion(data: [..] const u8, offset: u64) fail
{
    let tag = readU32(data, offset)
    if tag == TAG_WOF2
    {
        fault(0x0E)
    }

    if tag != TAG_SFNT and tag != TAG_TRUE and tag != TAG_OTTO
    {
        fault(0x02)
    }
}

// Returns how many faces the font data holds: the face count of a `ttcf`
// collection, and one for a bare font file.
#[Swag.Propagate]
func countFacesIn(data: [..] const u8)->u32 fail
{
    if data.count < 12
    {
        fault(0x02)
    }

    if readU32(data, 0) == TAG_TTCF
    {
        let faceCount = readU32(data, 8)
        if not faceCount
        {
            fault(0x02)
        }

        assertRange(data, 12, cast(u64, faceCount) * 4)
        return faceCount
    }

    if readU32(data, 0) == TAG_WOFF
    {
        discard readWoffDirectory(data)
        return 1
    }

    checkSfntVersion(data, 0)
    return 1
}

// Returns the offset of the offset table 'faceIndex' selects.
//
// A collection stores one such offset per face after a twelve-byte header; every
// table record inside a member still addresses the whole file, so only the
// directory moves.
#[Swag.Propagate]
func findFaceOffset(data: [..] const u8, faceIndex: u32)->u64 fail
{
    if data.count < 12
    {
        fault(0x02)
    }

    var offset = 0_u64
    if readU32(data, 0) == TAG_TTCF
    {
        if faceIndex >= readU32(data, 8)
        {
            fault(0x0F)
        }

        offset = cast(u64, readU32(data, 12 + cast(u64, faceIndex) * 4))
    }
    else if faceIndex != 0
    {
        fault(0x0F)
    }

    checkSfntVersion(data, offset)
    return offset
}

// Locates one table of the directory at 'faceOffset', without building a face.
func findTableAt(data: [..] const u8, faceOffset: u64, tag: u32)->maybe [..] const u8 fail
{
    let numTables = try readU16(data, faceOffset + 4)
    for index in numTables
    {
        let base = faceOffset + 12 + cast(u64, index) * 16
        if try readU32(data, base) != tag
        {
            continue
        }

        return try getSlice(data, try readU32(data, base + 8), try readU32(data, base + 12))
    }

    return null
}

// Returns the family name one face of a font file declares.
//
// Only the offset table and the 'name' table are read, which is what lets a
// collection be searched for a family without loading each of its faces in turn.
#[Swag.Propagate]
func familyNameIn(data: [..] const u8, faceIndex: u32)->String fail
{
    if data.count >= 4 and readU32(data, 0) == TAG_WOFF
    {
        let sfnt = inflateWoff(data)
        return familyNameIn(sfnt.toSlice(), faceIndex)
    }

    let faceOffset = findFaceOffset(data, faceIndex)
    let nameTable  = findTableAt(data, faceOffset, TAG_NAME)
    if not nameTable
    {
        fault(0x91)

        // The guard above raises, but "fault" is an ordinary fallible call: nothing marks it as
        // never returning, so the proof has to be stated here.
    }

    let familyName = decodeBestName(unwrap nameTable, NAME_ID_FAMILY)
    if familyName.isEmpty()
    {
        return DEFAULT_FAMILY_NAME
    }

    return familyName
}

// Catalog readers need names and style tables, not a glyph workspace or a copy of the file.
#[Swag.Propagate]
func metadataIn(data: [..] const u8, faceIndex: u32)->FaceMetadata fail
{
    if data.count >= 4 and readU32(data, 0) == TAG_WOFF
    {
        let sfnt = inflateWoff(data)
        return metadataIn(sfnt.toSlice(), faceIndex)
    }

    let faceOffset = findFaceOffset(data, faceIndex)
    let nameTable  = findTableAt(data, faceOffset, TAG_NAME)
    if not nameTable
    {
        fault(0x91)
    }

    let names = unwrap nameTable
    var result: FaceMetadata
    result.familyName = decodeBestName(names, NAME_ID_FAMILY)
    result.styleName  = decodeBestName(names, NAME_ID_STYLE)
    if result.familyName.isEmpty()
    {
        result.familyName = DEFAULT_FAMILY_NAME
    }

    if result.styleName.isEmpty()
    {
        result.styleName = DEFAULT_STYLE_NAME
    }

    result.typographicFamilyName = decodeBestName(names, NAME_ID_TYPOGRAPHIC_FAMILY)
    result.typographicStyleName  = decodeBestName(names, NAME_ID_TYPOGRAPHIC_STYLE)
    if result.typographicFamilyName.isEmpty()
    {
        result.typographicFamilyName = result.familyName
    }

    if result.typographicStyleName.isEmpty()
    {
        result.typographicStyleName = result.styleName
    }

    var bold   = result.styleName.contains("Bold")
    var italic = result.styleName.contains("Italic") or result.styleName.contains("Oblique")
    if let head = findTableAt(data, faceOffset, TAG_HEAD)
    {
        let macStyle = readU16(head, 44)
        bold   = bold or (macStyle & 1) != 0
        italic = italic or (macStyle & 2) != 0
    }

    var weight = 0_u16
    if let os2 = findTableAt(data, faceOffset, TAG_OS2)
    {
        weight = readU16(os2, 4)
        result.embedding = readU16(os2, 8)
        let widthClass = readU16(os2, 6)
        if widthClass >= 1 and widthClass <= 9
        {
            result.widthClass = widthClass
        }

        let version   = readU16(os2, 0)
        let selection = readU16(os2, 62)
        bold   = bold or (selection & 0x20) != 0
        italic = italic or (selection & 1) != 0 or (version >= 4 and (selection & 0x200) != 0)
    }

    if let post = findTableAt(data, faceOffset, TAG_POST)
    {
        if post.count < 32
        {
            fault(0x9B)
        }

        result.isFixedPitch       = readU32(post, 12) != 0
        result.italicAngle        = readS32(post, 4)
        result.underlinePosition  = readS16(post, 8)
        result.underlineThickness = readS16(post, 10)
    }

    result.weight = weight >= 1 and weight <= 1000 ? weight : bold ? 700_u16 : 400_u16
    if bold or result.weight >= 700
    {
        result.style |= .Bold
    }

    if italic
    {
        result.style |= .Italic
    }

    return result
}

// Reads optional identity text separately from the names needed by the system font catalog.
#[Swag.Propagate]
func identityIn(data: [..] const u8, faceIndex: u32)->FaceIdentity fail
{
    if data.count >= 4 and readU32(data, 0) == TAG_WOFF
    {
        let sfnt = inflateWoff(data)
        return identityIn(sfnt.toSlice(), faceIndex)
    }

    let faceOffset = findFaceOffset(data, faceIndex)
    var result: #returntype
    if let names = catch findTableAt(data, faceOffset, TAG_NAME) orelse null
    {
        result.fullName         = catch decodeBestName(names, NAME_ID_FULL) orelse {}
        result.postScriptName   = catch decodeBestName(names, NAME_ID_POSTSCRIPT) orelse {}
        result.uniqueIdentifier = catch decodeBestName(names, NAME_ID_UNIQUE_IDENTIFIER) orelse {}
        result.manufacturer     = catch decodeBestName(names, NAME_ID_MANUFACTURER) orelse {}
        result.description      = catch decodeBestName(names, NAME_ID_DESCRIPTION) orelse {}
        result.license          = catch decodeBestName(names, NAME_ID_LICENSE) orelse {}
        result.licenseUrl       = catch decodeBestName(names, NAME_ID_LICENSE_URL) orelse {}
    }

    if let os2 = catch findTableAt(data, faceOffset, TAG_OS2) orelse null
    {
        if os2.count >= 62
        {
            let vendor = os2[58 until 62]
            for byte in vendor where byte < 0x20 or byte > 0x7E
            {
                return result
            }

            result.vendorId = String.from(cast(string, vendor))
        }
    }

    return result
}

// Fills the per-glyph advances of a PostScript face from its charstrings.
//
// A bare CFF or Type 1 program ships no `hmtx`, and the advance of a charstring glyph is
// stated inside the charstring itself. Resolving it stops at the first stack-clearing
// operator, so this costs a fraction of interpreting the outline.
func buildCharstringMetrics(faceData: *FaceImpl, advances: *Array!{u16}) fail
{
    let glyphCount = faceData.face.glyphCount
    advances.resize(glyphCount)

    for gid in glyphCount
    {
        var width = 0.0_f64
        if faceData.outlineSource == .Cff
        {
            width = try type2CharstringWidth(faceData.cffFont(), gid)
        }
        else
        {
            width = try type1CharstringWidth(faceData.type1Font(), gid)
        }

        advances[gid] = cast(u16, Math.clamp(Math.round(width), 0.0, cast(f64, Swag.U16.Max)))
    }
}

// Builds a Unicode map for a font program that ships none of its own.
//
// The font's built-in encoding says which glyph each code selects, and StandardEncoding
// says which character that code stands for; together they answer a character lookup
// without inventing a mapping the font never declared.
func buildSyntheticCMap(faceData: *FaceImpl, cmap: *HashTable!{u32, u32})
{
    for code in 256_u32
    {
        let gid = faceData.glyphIndexByCode(code)
        if not gid
        {
            continue
        }

        let value = standardEncodingRune(cast(u8, code))
        if value
        {
            cmap.add(cast(u32, value), gid, updateValue: false)
        }
    }

    // A subset that names its glyphs by code point still resolves, which is the convention
    // a document writer falls back to when no standard name fits.
    func addNamedGlyph(cmap: *HashTable!{u32, u32}, name: string, gid: u64)
    {
        let value = glyphNameRune(name)
        if value
        {
            cmap.add(cast(u32, value), cast(u32, gid), updateValue: false)
        }
    }

    if faceData.outlineSource == .Cff
    {
        for name, gid in faceData.cffFont().glyphNames.entries
        {
            addNamedGlyph(cmap, name, gid)
        }
    }
    else
    {
        for name, gid in faceData.type1Font().glyphNames
        {
            addNamedGlyph(cmap, name, gid)
        }
    }
}

// Builds a face around a font program that carries no sfnt wrapper.
//
// PDF hands a bare CFF or Type 1 program straight from the file, so every metric an
// OpenType face would read from a table has to come from the program's own header.
func parseProgramFace(faceData: *FaceImpl, fallbackFamilyName: string) fail
{
    let data   = faceData.fontBytes()
    var name: String
    var italic = false
    var bold   = false

    if faceData.outlineSource == .Cff
    {
        try faceData.loadCff(data)
        let font = faceData.cffFont()
        faceData.unitsPerEm = font.unitsPerEm
        faceData.face.setGlyphCount(font.charStrings.count())
        faceData.face.setHeader(faceData.unitsPerEm, font.xMin, font.yMin, font.xMax, font.yMax)
        name   = font.fontName
        italic = font.italic
        bold   = font.bold
    }
    else
    {
        try faceData.loadType1(data)
        let font = faceData.type1Font()
        faceData.unitsPerEm = font.unitsPerEm
        faceData.face.setGlyphCount(cast(u32, font.charstrings.count))
        faceData.face.setHeader(faceData.unitsPerEm, font.xMin, font.yMin, font.xMax, font.yMax)
        name   = font.fontName
        italic = font.italic
        bold   = font.bold
    }

    if not faceData.face.glyphCount
    {
        try fault(0xBA)

        // The design bounding box is the only vertical information such a program states, and
        // it is what a renderer needs a line height for.
    }

    let ascender  = cast(s16, faceData.face.bbox.yMax)
    let descender = cast(s16, faceData.face.bbox.yMin)
    faceData.face.setHorizontalMetrics(ascender, descender, 0, cast(s16, faceData.face.bbox.xMax))

    if not name.length
    {
        name = String.from(fallbackFamilyName.count ? fallbackFamilyName : DEFAULT_FAMILY_NAME)
    }

    faceData.face.setNames(name, String.from(DEFAULT_STYLE_NAME))
    faceData.face.setUnderline(cast(s16, -(cast(s32, faceData.unitsPerEm) / 10)), cast(s16, (faceData.unitsPerEm / 20)))

    var style = StyleFlag.None
    if bold
    {
        style |= .Bold
    }

    if italic
    {
        style |= .Italic
    }

    faceData.face.setStyle(style)

    faceData.sharedProgramTables = try faceData.fontSource.cachedProgramTables(faceData)
    if not faceData.sharedProgramTables
    {
        try buildCharstringMetrics(faceData, ref faceData.programTables.advances)
        buildSyntheticCMap(faceData, ref faceData.programTables.cmap)
    }

    initFaceRecords(faceData)
}

#[Swag.Propagate]
func parseFace(faceData: *FaceImpl, faceIndex: u32, fallbackFamilyName: string = "") fail
{
    let data       = faceData.fontBytes()
    let faceOffset = findFaceOffset(data, faceIndex)

    let numTables = readU16(data, faceOffset + 4)
    let directory = getSlice(data, faceOffset + 12, cast(u64, numTables) * 16)
    var entry     = cast([*] const u32, directory.buffer)

    // Widen the packed offsets and lengths before adding the extents.
    let limit     = Math.Simd.splat(data.count)
    var remaining = numTables
    while remaining >= 2
    {
        let first  = Math.Simd.load(entry)
        let second = Math.Simd.load(entry + 4)
        let fields = Math.bigEndianToNative(Math.Simd.interleaveHigh(first, second))
        let ends   = Math.Simd.widenLow(fields) + Math.Simd.widenHigh(fields)
        if Math.Simd.anyTrue(ends > limit)
        {
            fault(0x03)
        }

        remaining -= 2
        entry     += 8
    }

    if remaining
    {
        let end = cast(u64, Math.bigEndianToNative(entry[2])) + Math.bigEndianToNative(entry[3])
        if end > data.count
        {
            fault(0x03)
        }
    }

    faceData.sfntDirectory = directory

    var cffTable = findTable(faceData, TAG_CFF)
    if not cffTable.tag and peekU32(data, faceOffset) == TAG_OTTO
    {
        cffTable = findTable(faceData, TAG_CFF2)
    }

    let cff2 = cffTable.tag == TAG_CFF2
    if cffTable.tag
    {
        faceData.outlineSource = .Cff
    }

    let head = getTableSlice(faceData, TAG_HEAD, 0x8E)
    if head.count < 54
    {
        fault(0xB9)
    }

    faceData.unitsPerEm = readU16(head, 18)
    if faceData.unitsPerEm < 16 or faceData.unitsPerEm > 16_384
    {
        fault(0x08)
    }

    faceData.face.setHeader(faceData.unitsPerEm, readS16(head, 36), readS16(head, 38), readS16(head, 40), readS16(head, 42))
    faceData.macStyle         = readU16(head, 44)
    faceData.indexToLocFormat = readS16(head, 50)

    let hhea = getTableSlice(faceData, TAG_HHEA, 0x8F)
    if hhea.count < 36
    {
        fault(0x8F)
    }

    let ascender  = readS16(hhea, 4)
    let descender = readS16(hhea, 6)
    faceData.lineGap = readS16(hhea, 8)
    faceData.face.setHorizontalMetrics(ascender, descender, faceData.lineGap, readS16(hhea, 10))
    faceData.numLongMetrics = readU16(hhea, 34)

    let maxp = getTableSlice(faceData, TAG_MAXP, 0x8E)
    if maxp.count < 6
    {
        fault(0x8E)
    }

    faceData.face.setGlyphCount(readU16(maxp, 4))

    parseHorizontalMetrics(faceData)
    buildVerticalGlyphMetrics(faceData)

    // A CFF-flavoured OpenType file keeps its outlines in charstrings, so it has neither
    // `glyf` nor the `loca` index into it; everything else it declares is unchanged.
    if faceData.outlineSource == .Cff
    {
        faceData.loadCff(getSlice(data, cffTable.offset, cffTable.length), cff2)
        if cff2
        {
            let font = faceData.cffFont()
            if font.charStrings.count() != faceData.face.glyphCount
            {
                fault(0x08)
            }

            if font.matrixScale and Math.abs(font.matrixScale * faceData.unitsPerEm - 1.0) > 1e-10
            {
                fault(0x07)
            }
        }
    }
    else
    {
        buildGlyphLocations(faceData)
    }

    let isSubset = fallbackFamilyName.count != 0
    parseCMap(faceData, isSubset)
    if not faceData.hasCMap and faceData.outlineSource == .Cff and not cff2
    {
        buildSyntheticCMap(faceData, ref faceData.programTables.cmap)
    }

    parseNames(faceData, fallbackFamilyName)
    parsePost(faceData, isSubset or faceData.outlineSource == .Cff)
    parseKern(faceData)
    parseGpos(faceData)
    parseOS2(faceData)

    var style = StyleFlag.None
    if (faceData.macStyle & 0x0001) != 0 or faceData.face.styleName.contains(cast(string, "Bold"))
    {
        style |= .Bold
    }

    if (faceData.macStyle & 0x0002) != 0 or faceData.face.styleName.contains(cast(string, "Italic"))
    {
        style |= .Italic
    }

    faceData.face.setStyle(style)

    initFaceRecords(faceData)
}
