#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// Formats 12 and 13 share the packed group layout. Only the glyph calculation differs.
private func validateCMapGroups!{sequential: bool}(subTable: [..] const u8, glyphCount: u32) fail
{
    let groupCount = try readU32(subTable, 12)
    try checkCMapRecords(subTable, 16, groupCount, 12)

    var record          = 16_u64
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
            let row0      = Slice.loadAt!{Math.Simd.U32x4}(subTable, record)
            let row1      = Slice.loadAt!{Math.Simd.U32x4}(subTable, record + 12)
            let row2      = Slice.loadAt!{Math.Simd.U32x4}(subTable, record + 24)
            let row3      = Slice.loadAt!{Math.Simd.U32x4}(subTable, record + 36)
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
                try fault(.BrokenFile)
            }

            #static if sequential
            {
                if Swag.vecMask(glyphs >= glyphLimit) or Swag.vecMask(ends - starts >= glyphLimit - glyphs)
                {
                    try fault(.BrokenFile)
                }
            }
            else
            {
                if Swag.vecMask((glyphs >= glyphLimit) & (glyphs != Swag.vecSplat(0_u32)))
                {
                    try fault(.BrokenFile)
                }
            }

            previousEndCode = ends[3]
            record          += 48
            checked         += 4
        }
    }

    for index in checked until groupCount
    {
        let startCode  = Math.readBigEndian!{u32}(subTable, record)
        let endCode    = Math.readBigEndian!{u32}(subTable, record + 4)
        let startGlyph = Math.readBigEndian!{u32}(subTable, record + 8)
        if startCode > endCode or endCode > 0x10FFFF or (index and startCode <= previousEndCode)
        {
            try fault(.BrokenFile)
        }

        #static if sequential
        {
            if cast(u64, startGlyph) + (endCode - startCode) >= glyphCount
            {
                try fault(.BrokenFile)
            }
        }
        else
        {
            if startGlyph and startGlyph >= glyphCount
            {
                try fault(.BrokenFile)
            }
        }

        previousEndCode = endCode
        record += 12
    }
}

struct CMapSelection
{
    // The place of each map in the bytes of the table, or an empty one.
    base:      FontRange
    variation: FontRange

    format:     u16
    platformID: u16
    encodingID: u16
}

// Returns the bytes one subtable declares as its own, checked against the least its format needs.
//
// Keeping lookups inside that extent prevents a truncated map from consuming the next subtable.
// A format this module does not read answers null.
private func cmapSubTable(bytes: [..] const u8, format: u16)->maybe [..] const u8 fail
    where result from bytes
{
    var length, minimum: u64
    switch format
    {
    case 0, 4, 6:
        length  = try readU16(bytes, 2)
        minimum = format == 0 ? 262 : format == 4 ? 18 : 10

    case 8, 10, 12, 13:
        length  = try readU32(bytes, 4)
        minimum = format == 8 ? 8208 : format == 10 ? 20 : 16
        if format >= 12 and try readU16(bytes, 2) != 0
        {
            try fault(.BrokenFile)
        }

    case 14:
        length  = try readU32(bytes, 2)
        minimum = 10

    default:
        return null
    }

    if length < minimum
    {
        try fault(.BrokenFile)
    }

    return try getSlice(bytes, 0, length)
}

// Requires `count` records of `recordSize` bytes to fit between `first` and the end of a subtable.
private func checkCMapRecords(subTable: [..] const u8, first: u64, count: u32, recordSize: u64) fail
{
    if count > (subTable.count - first) / recordSize
    {
        try fault(.BrokenFile)
    }
}

// Four parallel arrays each contain segCount 16-bit entries, with the fixed header and
// reservedPad taking 16 bytes in total.
private func validateCMapSegments(subTable: [..] const u8) fail
{
    let doubledCount = try readU16(subTable, 6)
    if not doubledCount or
       (doubledCount & 1) != 0 or
       subTable.count < 16_u64 + cast(u64, doubledCount) * 4
    {
        try fault(.BrokenFile)
    }
}

// Format 8 groups hold either single UTF-16 units or packed surrogate pairs, never both.
private func validateMixedCMapGroups(subTable: [..] const u8, glyphCount: u32) fail
{
    func isSurrogatePair(code: u32)->bool
    {
        let high = code >> 16
        let low  = code & 0xFFFF
        return high >= 0xD800 and high <= 0xDBFF and low >= 0xDC00 and low <= 0xDFFF
    }

    let groupCount = try readU32(subTable, 8204)
    try checkCMapRecords(subTable, 8208, groupCount, 12)

    var previousEndCode = 0_u32
    for index in groupCount
    {
        let group       = 8208_u64 + cast(u64, index) * 12
        let startCode   = try readU32(subTable, group)
        let endCode     = try readU32(subTable, group + 4)
        let startGlyph  = try readU32(subTable, group + 8)
        let startsInBmp = startCode <= 0xFFFF
        let endsInBmp   = endCode <= 0xFFFF
        if startCode > endCode or (index and startCode <= previousEndCode) or startsInBmp != endsInBmp
        {
            try fault(.BrokenFile)
        }

        let validCodes = startsInBmp ? startCode > 0xDFFF or endCode < 0xD800 :
                         isSurrogatePair(startCode) and isSurrogatePair(endCode)
        if not validCodes or cast(u64, startGlyph) + (endCode - startCode) >= glyphCount
        {
            try fault(.BrokenFile)
        }

        previousEndCode = endCode
    }
}

// Format 14 lists its selectors in order, each with an optional default and non-default list.
private func validateVariationSelectors(subTable: [..] const u8) fail
{
    let recordCount = try readU32(subTable, 6)
    let recordsEnd  = 10_u64 + cast(u64, recordCount) * 11
    try assertRange(subTable, 0, recordsEnd)

    var previousSelector = 0_u32
    for index in recordCount
    {
        let record   = 10_u64 + cast(u64, index) * 11
        let selector = try readU24(subTable, record)
        if index and selector <= previousSelector
        {
            try fault(.BrokenFile)
        }

        previousSelector = selector
        try checkVariationList(subTable, try readU32(subTable, record + 3), recordsEnd, 4)
        try checkVariationList(subTable, try readU32(subTable, record + 7), recordsEnd, 5)
    }
}

private func checkVariationList(subTable: [..] const u8, offset: u32, recordsEnd, recordSize: u64) fail
{
    if not offset
    {
        return
    }

    if offset < recordsEnd
    {
        try fault(.BrokenFile)
    }

    let valueCount = try readU32(subTable, offset)
    try checkCMapRecords(subTable, cast(u64, offset) + 4, valueCount, recordSize)
}

func selectCMap(cmapTable: [..] const u8, glyphCount: u32)->CMapSelection fail
{
    let count = try readU16(cmapTable, 2)

    var result: #returntype
    var bestScore = -1
    var validatedGroupOffset = Swag.U64.Max

    for index in count
    {
        let record     = 4_u64 + cast(u64, index) * 8
        let platformID = try readU16(cmapTable, record)
        let encodingID = try readU16(cmapTable, record + 2)
        let offset     = try readU32(cmapTable, record + 4)
        try assertRange(cmapTable, offset, 0)
        let remaining = cmapTable[offset to]
        let format    = try readU16(remaining, 0)
        let subTable  = try cmapSubTable(remaining, format)
        if not subTable
        {
            continue
        }

        switch format
        {
        case 4:
            try validateCMapSegments(subTable)

        case 6:
            try checkCMapRecords(subTable, 10, try readU16(subTable, 8), 2)

        case 8:
            try validateMixedCMapGroups(subTable, glyphCount)

        case 10:
            try checkCMapRecords(subTable, 20, try readU32(subTable, 16), 2)

        case 12, 13:

            // Different platform records can point at the same grouped map.
            if validatedGroupOffset != offset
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

        case 14:

            // Variation sequences supplement the selected map rather than compete with
            // it: they resolve a base character already mapped elsewhere.
            try validateVariationSelectors(subTable)
            result.variation = {offset, subTable.count}
            continue
        }

        let score = scoreCMapFormat(format) + scoreNameRecord(platformID, encodingID, 0)
        if score > bestScore
        {
            bestScore         = score
            result.base       = {offset, subTable.count}
            result.format     = format
            result.platformID = platformID
            result.encodingID = encodingID
        }
    }

    return result
}

// Selects the richest character map. Rendering-only subsets may omit a base map
// because their caller addresses glyphs by index or through its own encoding.
func parseCMap(face: *Face, allowMissing: bool) fail
    where locks FontSource
    where ends face.fontSource
{
    if allowMissing and not findTable(face, TAG_CMAP).tag
    {
        return
    }

    let table     = try getTableRange(face, TAG_CMAP, .MissingCmap)
    let selection = try face.fontSource.cachedCMap(face.fontBytes(), table, face.glyphCount)
    face.variationCMap = selection.variation.from(table)
    if not selection.base.isEmpty()
    {
        face.chosenCMap = selection.base.from(table)
        face.cmapFormat = selection.format
        face.hasCMap    = true
        face.selectCharMap(selection.platformID, selection.encodingID)
    }
    else if not allowMissing
    {
        try fault(.CmapFormat)
    }
}
