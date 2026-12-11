#global if #command == Swag.CompilerCommand.Test

using Swag, Core

func parseTestTableRecord(bytes: *Array!{u8}, tag: u32)->u64
{
    for index in readBigU16(bytes, 4)
    {
        let record = 12_u64 + cast(u64, index) * 16
        if readBigU32(bytes, record) == tag
        {
            return record
        }
    }

    Swag.require(false, "font fixture must contain the requested table")
    return 0
}

func buildPredefinedCffCharset(charset: u8)->Array!{u8}
{
    var result: Array!{u8}
    result.add([
        0x01, 0x00, 0x04, 0x04,                       // Header
        0x00, 0x01, 0x01, 0x01, 0x02, 0x41,           // Name INDEX
        0x00, 0x01, 0x01, 0x01, 0x05,                 // Top DICT INDEX
        0x8C, 0x0F, 0xA2, 0x11,                       // charset 1, CharStrings offset 23
        0x00, 0x00, 0x00, 0x00,                       // String and GlobalSubrs INDEX
        0x00, 0x03, 0x01, 0x01, 0x02, 0x03, 0x04,     // Three-entry CharStrings INDEX
        0x0E, 0x0E, 0x0E])
    result[15] = 139 + charset
    return result
}

func buildCffExpertEncoding()->Array!{u8}
{
    var result: Array!{u8}
    result.add([
        0x01, 0x00, 0x04, 0x04,                       // Header
        0x00, 0x01, 0x01, 0x01, 0x02, 0x41,           // Name INDEX
        0x00, 0x01, 0x01, 0x01, 0x07,                 // Top DICT INDEX
        0x8C, 0x0F, 0x8C, 0x10, 0xA4, 0x11,           // charset 1, ExpertEncoding, CharStrings 25
        0x00, 0x00, 0x00, 0x00,                       // String and GlobalSubrs INDEX
        0x00, 0x03, 0x01, 0x01, 0x02, 0x03, 0x04,     // Three-entry CharStrings INDEX
        0x0E, 0x0E, 0x0E])
    return result
}

func buildCffWithFdSelectPrefix()->Array!{u8}
{
    var result: Array!{u8}
    result.add([0x01, 0x00, 0x04, 0x04, 0x00, 0x01, 0x01, 0x01, 0x02, 0x41])     // Header and Name INDEX end at 10.
    result.add([0x00, 0x01, 0x01, 0x01, 0x10, 0xF8, 0x1B, 0xF8, 0x1C, 0x8B, 0x0C, 0x1E, 0xC4, 0x0C, 0x24, 0xC9, 0x0C, 0x25, 0xBE, 0x11])     // Top DICT INDEX ends at 30.
    result.add([0x00, 0x02, 0x01, 0x01, 0x06, 0x0E, 0x41, 0x64, 0x6F, 0x62, 0x65, 0x49, 0x64, 0x65, 0x6E, 0x74, 0x69, 0x74, 0x79])           // Adobe and Identity String INDEX ends at 49.
    result.add([0x00, 0x00, 0x00, 0x01, 0x01, 0x01, 0x02, 0x0E])     // Empty Global Subrs and one-glyph CharStrings end at 57.
    result.add([0x00, 0x01, 0x01, 0x01, 0x01])     // One empty FD DICT; FDArray ends at 62.
    return result
}

func buildTwoGlyphCffWithFdSelectPrefix()->Array!{u8}
{
    var result: Array!{u8}

    // Header and Name INDEX end at 10.
    result.add([0x01, 0x00, 0x04, 0x04, 0x00, 0x01, 0x01, 0x01, 0x02, 0x41])

    // Top DICT INDEX ends at 30.
    result.add([0x00, 0x01, 0x01, 0x01, 0x10, 0xF8, 0x1B, 0xF8, 0x1C, 0x8B, 0x0C, 0x1E, 0xC6, 0x0C, 0x24, 0xCC, 0x0C, 0x25, 0xBE, 0x11])

    // Adobe and Identity String INDEX ends at 49.
    result.add([0x00, 0x02, 0x01, 0x01, 0x06, 0x0E, 0x41, 0x64, 0x6F, 0x62, 0x65, 0x49, 0x64, 0x65, 0x6E, 0x74, 0x69, 0x74, 0x79])

    // Empty Global Subrs and two-glyph CharStrings end at 59.
    result.add([0x00, 0x00, 0x00, 0x02, 0x01, 0x01, 0x02, 0x03, 0x0E, 0x0E])

    // Two empty FD DICTs; FDArray ends at 65.
    result.add([0x00, 0x02, 0x01, 0x01, 0x01, 0x01])
    return result
}

#test
{
    let valueU16 = expect readU16(ReaderBytes, 0)
    Swag.require(valueU16 == 0x1234)

    let valueS16 = expect readS16(ReaderBytes, 2)
    Swag.require(valueS16 == -128)

    let valueU32 = expect readU32(ReaderBytes, 0)
    Swag.require(valueU32 == 0x1234FF80)

    let valueS32 = expect readS32(ReaderS32Bytes, 0)
    Swag.require(valueS32 == -128)

    let valueF2Dot14 = expect readF2Dot14(FixedPointBytes, 0)
    Swag.require(Math.abs(valueF2Dot14 - 0.5) < 0.0001)

    var err6Outcome: Swag.Error
    discard catch assertRange(ReaderBytes, 0, 16) into err6Outcome
    let err6 = err6Outcome.value()
    Swag.require(err6 != null)

    var errOverflowOutcome: Swag.Error
    discard catch assertRange(ReaderBytes, Swag.U64.Max, 1) into errOverflowOutcome
    let errOverflow = errOverflowOutcome.value()
    Swag.require(errOverflow != null)
}

#test
{
    Swag.require(peekU16(ReaderBytes, Swag.U64.Max) == 0)
    Swag.require(peekU16(ReaderBytes, Swag.U64.Max - 1) == 0)
    Swag.require(peekU24(ReaderBytes, Swag.U64.Max) == 0)
    Swag.require(peekU24(ReaderBytes, Swag.U64.Max - 1) == 0)
    Swag.require(peekU32(ReaderBytes, Swag.U64.Max) == 0)
    Swag.require(peekU32(ReaderBytes, Swag.U64.Max - 3) == 0)
}

#test
{
    // CFF INDEX offsets are one-based and must be monotonic. Otherwise a later
    // item can point backward even though the final offset remains in bounds.
    const BadCffIndex: [8] u8 = [0x00, 0x02, 0x01, 0x01, 0x03, 0x02, 0xAA, 0xBB]
    var rejected: Swag.Error
    discard catch readCffIndex(BadCffIndex, 0) into rejected
    Swag.require(rejected.value() != null)

    // The declared entry count also needs a complete packed offset table.
    const TruncatedCffIndex: [6] u8 = [0x00, 0x01, 0x02, 0x00, 0x01, 0x00]
    discard catch readCffIndex(TruncatedCffIndex, 0) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // A packed INDEX can start inside a table and give an item zero bytes.
    const IndexBytes: [17] u8 = [0xAA, 0, 2, 4,
                                 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 2,
                                 0xBB]
    let index = expect readCffIndex(IndexBytes, 1)
    Swag.require(index.count() == 2 and index.end == IndexBytes.count)
    Swag.require(index.item(0).count == 0 and index.item(2).count == 0)
    let item = index.item(1)
    Swag.require(item.count == 1 and item[0] == 0xBB)

    var invalidEnd = IndexBytes
    invalidEnd[15] = 3
    var rejected: Swag.Error
    discard catch readCffIndex(invalidEnd, 1) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // Check decreases in a vector group and across its boundaries, including the scalar tail.
    const Offsets: [11] u8 = [1, 1, 2, 3, 5, 5, 6, 6, 7, 8, 8]
    for width in [2_u8, 3, 4]
    {
        var bytes: Array!{u8}
        bytes.resize(3 + Offsets.count * width + 7)
        writeBigU16(ref bytes, 0, Offsets.count - 1)
        bytes[2] = width
        for offset, index in Offsets
        {
            bytes[2 + (index + 1) * width] = offset
        }

        let index = expect readCffIndex(bytes.toSlice(), 0)
        Swag.require(index.count() == Offsets.count - 1)
        Swag.require(index.end == bytes.count and index.item(0).count == 0 and index.item(3).count == 2)

        for position in [2_u64, 5, 10]
        {
            let field = 2 + (position + 1) * width
            let saved = bytes[field]
            bytes[field] = 0
            var rejected: Swag.Error
            discard catch readCffIndex(bytes.toSlice(), 0) into rejected
            Swag.require(rejected.value() != null)
            bytes[field] = saved
        }
    }
}

#test
{
    // The predefined Expert charsets map glyph IDs through their canonical SIDs.
    var expertBytes = buildPredefinedCffCharset(1)
    let expert      = expect parseCffFont(expertBytes.toSlice())
    Swag.require(expert.glyphNames.entries[2] == "exclamsmall")

    let expertSubsetBytes = buildPredefinedCffCharset(2)
    let expertSubset      = expect parseCffFont(expertSubsetBytes.toSlice())
    Swag.require(expertSubset.glyphNames.entries[2] == "dollaroldstyle")

    let encodingBytes  = buildCffExpertEncoding()
    var expertEncoding = expect parseCffFont(encodingBytes.toSlice())
    Swag.require(not expertEncoding.glyphNames.ready.isRaised())
    Swag.require(expertEncoding.glyphIndexByCode(33) == 2)
    Swag.require(expertEncoding.glyphNames.ready.isRaised())
    Swag.require(expertEncoding.glyphIndexByCode(0) == 0)
    Swag.require(expertEncoding.glyphIndexByCode(256) == 0)
}

private struct CffNameLookup
{
    late font:  *CffFont
    late start: *Swag.Semaphore
    glyph:      u32
}

private func lookupCffName(thread: *const Threading.Thread)
{
    let lookup = cast(*CffNameLookup, unwrap thread.userParam)
    lookup.start.acquire()
    lookup.glyph = lookup.font.glyphNames.glyphIndex("exclamsmall")
}

#test
{
    let bytes = buildCffExpertEncoding()
    for 16
    {
        var font   = expect parseCffFont(bytes.toSlice())
        var start:   Swag.Semaphore
        var first  = CffNameLookup{font: ref font, start: ref start}
        var second = CffNameLookup{font: ref font, start: ref start}
        var threads: [2] Threading.Thread
        discard expect threads[0].init(ref lookupCffName, ref first)
        discard expect threads[1].init(ref lookupCffName, ref second)
        discard expect threads[0].start()
        discard expect threads[1].start()
        start.release(2)
        threads[0].wait()
        threads[1].wait()
        Swag.require(first.glyph == 2 and second.glyph == 2 and font.glyphNames.ready.isRaised())
    }
}

#test
{
    var bytes: Array!{u8}
    bytes.add([
        0x01, 0x00, 0x04, 0x04,                       // Header
        0x00, 0x01, 0x01, 0x01, 0x02, 0x41,           // Name INDEX
        0x00, 0x01, 0x01, 0x01, 0x05,                 // Top DICT INDEX
        0xB1, 0x0F, 0xA7, 0x11,                       // charset 38, CharStrings offset 28
        0x00, 0x01, 0x01, 0x01, 0x03, 0x66, 0x69,     // String INDEX holds a custom SID
        0x00, 0x00,     // GlobalSubrs INDEX
        0x00, 0x03, 0x01, 0x01, 0x02, 0x03, 0x04,     // Three-entry CharStrings INDEX
        0x0E, 0x0E, 0x0E,
        0x00, 0x01, 0x87, 0x01, 0x87])     // Format 0 charset repeats custom SID 391

    let face = expect Face.load(bytes.toSlice())
    defer face.destroy()
    bytes.fill(0)

    Swag.require(face.glyphName(1) == "fi")
    Swag.require(face.glyphName(2) == "fi")
    Swag.require(face.glyphIndexByName("fi") == 1)
    Swag.require(face.glyphIndexByCode(0xAE) == 1)
}

#test
{
    // A custom format-1 charset range must fit the remaining CharStrings.
    var completeCharset = buildPredefinedCffCharset(33)
    completeCharset.add([0x01, 0x00, 0x02, 0x01])
    let parsed = expect parseCffFont(completeCharset.toSlice())
    Swag.require(parsed.glyphNames.entries[2] == "quotedbl")

    var overlongCharset = buildPredefinedCffCharset(33)
    overlongCharset.add([0x01, 0x00, 0x02, 0x02])

    var rejected: Swag.Error
    discard catch parseCffFont(overlongCharset.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // Format-1 CFF encoding ranges must stay within byte codes.
    var completeEncoding = buildCffExpertEncoding()
    completeEncoding[17] = 0xAE
    completeEncoding.add([0x01, 0x01, 0xFE, 0x01])
    let parsed  = expect parseCffFont(completeEncoding.toSlice())
    let code255 = parsed.codeToGid.tryFind(255)
    Swag.require(code255 != null and code255.value == 2)

    var overlongEncoding = buildCffExpertEncoding()
    overlongEncoding[17] = 0xAE
    overlongEncoding.add([0x01, 0x01, 0xFF, 0x01])

    var rejected: Swag.Error
    discard catch parseCffFont(overlongEncoding.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // A format-0 charset must contain one SID for every glyph after .notdef.
    const TruncatedCharset: [32] u8 = [
        0x01, 0x00, 0x04, 0x04,                                   // header
        0x00, 0x01, 0x01, 0x01, 0x02, 0x41,                       // Name INDEX
        0x00, 0x01, 0x01, 0x01, 0x05, 0xA2, 0x11, 0xAA, 0x0F,     // Top DICT
        0x00, 0x00, 0x00, 0x00,                                   // String and GlobalSubrs INDEX
        0x00, 0x02, 0x01, 0x01, 0x02, 0x03, 0x0E, 0x0E,           // CharStrings INDEX
        0x00     // Charset format 0, missing glyph SID
        ]
    var rejected: Swag.Error
    discard catch parseCffFont(TruncatedCharset) into rejected
    Swag.require(rejected.value() != null)

    // A format-0 encoding's declared code count must fit its table extent.
    const TruncatedEncoding: [33] u8 = [
        0x01, 0x00, 0x04, 0x04,                                   // header
        0x00, 0x01, 0x01, 0x01, 0x02, 0x41,                       // Name INDEX
        0x00, 0x01, 0x01, 0x01, 0x05, 0xA2, 0x11, 0xAA, 0x10,     // Top DICT
        0x00, 0x00, 0x00, 0x00,                                   // String and GlobalSubrs INDEX
        0x00, 0x02, 0x01, 0x01, 0x02, 0x03, 0x0E, 0x0E,           // CharStrings INDEX
        0x00, 0x01     // Encoding format 0, count 1, missing code
        ]
    rejected = {}
    discard catch parseCffFont(TruncatedEncoding) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // A custom charset SID must address a standard string or the String INDEX.
    var invalidSidBytes = buildPredefinedCffCharset(34)
    invalidSidBytes.add([0x00, 0x01, 0x87, 0x01, 0x87])

    var rejected: Swag.Error
    discard catch parseCffFont(invalidSidBytes.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // A CID font's FDSelect must contain one FD index per glyph.
    var truncated = buildCffWithFdSelectPrefix()
    truncated.add([0x00])

    var rejected: Swag.Error
    discard catch parseCffFont(truncated.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // Format-3 FDSelect requires its range count, each range pair, and the final sentinel.
    var missingCount = buildCffWithFdSelectPrefix()
    missingCount.add([0x03])

    var rejected: Swag.Error
    discard catch parseCffFont(missingCount.toSlice()) into rejected
    Swag.require(rejected.value() != null)

    var missingRange = buildCffWithFdSelectPrefix()
    missingRange.add([0x03, 0x00, 0x01])
    rejected = {}
    discard catch parseCffFont(missingRange.toSlice()) into rejected
    Swag.require(rejected.value() != null)

    var missingSentinel = buildCffWithFdSelectPrefix()
    missingSentinel.add([0x03, 0x00, 0x01, 0x00, 0x00, 0x00])
    rejected = {}
    discard catch parseCffFont(missingSentinel.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // FDSelect values must index an entry in the font's FDArray.
    var invalidFormat0 = buildCffWithFdSelectPrefix()
    invalidFormat0.add([0x00, 0x01])

    var rejected: Swag.Error
    discard catch parseCffFont(invalidFormat0.toSlice()) into rejected
    Swag.require(rejected.value() != null)

    var invalidFormat3 = buildCffWithFdSelectPrefix()
    invalidFormat3.add([0x03, 0x00, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01])
    rejected = {}
    discard catch parseCffFont(invalidFormat3.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    var bytes: Array!{u8}
    bytes.add([
        0x01, 0x00, 0x04, 0x04,                       // Header
        0x00, 0x01, 0x01, 0x01, 0x02, 0x41,           // Name INDEX
        0x00, 0x01, 0x01, 0x01, 0x0C,                 // Top DICT INDEX
        0xF8, 0x1B, 0xF8, 0x1C, 0x8B, 0x0C, 0x1E,     // ROS Adobe Identity 0
        0xC4, 0x0F, 0xBA, 0x11,                       // Charset at 57, CharStrings at 47
        0x00, 0x02, 0x01, 0x01, 0x06, 0x0E,           // String INDEX
        0x41, 0x64, 0x6F, 0x62, 0x65, 0x49, 0x64, 0x65, 0x6E, 0x74, 0x69, 0x74, 0x79,
        0x00, 0x00,     // GlobalSubrs INDEX
        0x00, 0x03, 0x01, 0x01, 0x02, 0x03, 0x04, 0x0E, 0x0E, 0x0E,
        0x00, 0x00, 0x01, 0x00, 0x02])     // Format-0 identity charset

    let identity = expect Face.load(bytes.toSlice())
    defer identity.destroy()
    Swag.require(identity.glyphIndexByCid(1) == 1 and identity.glyphIndexByCid(2) == 2)
    Swag.require(identity.glyphIndexByCid(3) == 0)

    bytes[57] = 2
    bytes[61] = 1
    let ranged = expect Face.load(bytes.toSlice())
    defer ranged.destroy()
    Swag.require(ranged.glyphIndexByCid(1) == 1 and ranged.glyphIndexByCid(2) == 2)
    Swag.require(ranged.glyphIndexByCid(3) == 0)

    // The final byte of a format 1 or 2 range is required before reading it.
    for format in [1_u8, 2]
    {
        bytes[57] = format
        let limit = format == 1 ? 60 : 61
        var rejected: Swag.Error
        discard catch parseCffFont(bytes[until limit]) into rejected
        Swag.require(not rejected.isEmpty())
    }

    bytes[57] = 0

    // Nonidentity maps keep the final glyph index for a repeated CID.
    bytes[59], bytes[61] = 7
    var dense = expect parseCffFont(bytes.toSlice())
    Swag.require(dense.denseCidToGid.isEmpty())
    Swag.require(dense.glyphIndexByCid(1) == 0 and dense.glyphIndexByCid(7) == 2)
    Swag.require(dense.denseCidToGid.count == 8)

    // Separate faces of the same source may request its first CID lookup concurrently.
    let source = FontSource.copy(bytes.toSlice())
    let first  = expect source.loadFace()
    defer first.destroy()
    let second = expect source.loadFace()
    defer second.destroy()

    var firstGlyph: u32
    var group:      Swag.TaskGroup
    group.spawn(func|first, ref firstGlyph|()
    {
        firstGlyph = first.glyphIndexByCid(7)
    })
    let secondGlyph = second.glyphIndexByCid(7)
    group.wait()
    Swag.require(firstGlyph == 2 and secondGlyph == 2)

    bytes[58], bytes[60] = 0x7F
    let sparse = expect Face.load(bytes.toSlice())
    defer sparse.destroy()
    Swag.require(sparse.glyphIndexByCid(7) == 0 and sparse.glyphIndexByCid(0x7F07) == 2)
}

// A ranged charset validates its last records as well as its full vector groups.
#test
{
    const Ranges: [22] u8 = [
        0, 0, 0, 1,
        0x02, 0xBC, 0,       // CID 700, one glyph
        0x00, 0x03, 1,       // CID 3 through 4
        0x01, 0xF4, 15,      // CID 500 through 515
        0x01, 0x2C, 199,     // CID 300 through 499
        0x01, 0xA3, 78,      // CID 419 through 497
        0x01, 0xF4, 0]       // CID 500 again
    var font: CffFont
    font.charStrings.itemCount = 300
    font.block = Ranges
    expect readCidCharset(ref font, 3, font.charStrings.count())
    Swag.require(font.denseCidToGid.isEmpty())
    Swag.require(font.glyphIndexByCid(700) == 1)
    Swag.require(font.glyphIndexByCid(3) == 2 and font.glyphIndexByCid(4) == 3)
    Swag.require(font.glyphIndexByCid(419) == 220 and font.glyphIndexByCid(498) == 218)
    Swag.require(font.glyphIndexByCid(500) == 299 and font.glyphIndexByCid(701) == 0)

    var rejected:  Swag.Error
    var truncated: CffFont
    truncated.block = Ranges[0 until Ranges.count - 1]
    discard catch readCidCharset(ref truncated, 3, 300) into rejected
    Swag.require(not rejected.isEmpty())
}

#test
{
    // A format-3 FDSelect sentinel must equal the number of glyphs in the face.
    var completeCoverage = buildCffWithFdSelectPrefix()
    completeCoverage.add([0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x01])
    let parsed = expect parseCffFont(completeCoverage.toSlice())
    Swag.require(parsed.fdSelect.count and parsed.dictionaryIndex(0) == 0)

    var outOfRangeSentinel = buildCffWithFdSelectPrefix()
    outOfRangeSentinel.add([0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x02])

    var rejected: Swag.Error
    discard catch parseCffFont(outOfRangeSentinel.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // A format-3 FDSelect must start its first range at GID 0.
    var completeCoverage = buildTwoGlyphCffWithFdSelectPrefix()
    completeCoverage.add([0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x02])
    let parsed = expect parseCffFont(completeCoverage.toSlice())
    Swag.require(parsed.fdSelect.count and parsed.dictionaryIndex(1) == 0)

    var missingGlyphZero = buildTwoGlyphCffWithFdSelectPrefix()
    missingGlyphZero.add([0x03, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x02])

    var rejected: Swag.Error
    discard catch parseCffFont(missingGlyphZero.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // Format-3 FDSelect range starts must increase strictly.
    var orderedRanges = buildTwoGlyphCffWithFdSelectPrefix()
    orderedRanges.add([0x03, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x01, 0x01, 0x00, 0x02])
    let parsed = expect parseCffFont(orderedRanges.toSlice())
    Swag.require(parsed.dictionaryIndex(0) == 0 and parsed.dictionaryIndex(1) == 1)
    Swag.require(parsed.dictionaryIndex(2) == 0)

    var direct = buildTwoGlyphCffWithFdSelectPrefix()
    direct.add([0x00, 0x01, 0x00])
    let directParsed = expect parseCffFont(direct.toSlice())
    Swag.require(directParsed.dictionaryIndex(0) == 1 and directParsed.dictionaryIndex(1) == 0)

    var duplicateRangeStart = buildTwoGlyphCffWithFdSelectPrefix()
    duplicateRangeStart.add([0x03, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02])

    var rejected: Swag.Error
    discard catch parseCffFont(duplicateRangeStart.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // Encoding format 1 ranges cannot assign more GIDs than CharStrings contains.
    const OverlongRange: [35] u8 = [
        0x01, 0x00, 0x04, 0x04,                                   // header
        0x00, 0x01, 0x01, 0x01, 0x02, 0x41,                       // Name INDEX
        0x00, 0x01, 0x01, 0x01, 0x05, 0xA2, 0x11, 0xAA, 0x10,     // Top DICT
        0x00, 0x00, 0x00, 0x00,                                   // String and GlobalSubrs INDEX
        0x00, 0x02, 0x01, 0x01, 0x02, 0x03, 0x0E, 0x0E,           // CharStrings INDEX
        0x01, 0x01, 0x41, 0x01                                    // Format-1 range: two GIDs, only one non-.notdef glyph
        ]
    var rejected: Swag.Error
    discard catch parseCffFont(OverlongRange) into rejected
    Swag.require(rejected.value() != null)

    // Format 0 has the same bound when its explicit code count exceeds the glyphs.
    const OverlongCodes: [35] u8 = [
        0x01, 0x00, 0x04, 0x04,                                   // header
        0x00, 0x01, 0x01, 0x01, 0x02, 0x41,                       // Name INDEX
        0x00, 0x01, 0x01, 0x01, 0x05, 0xA2, 0x11, 0xAA, 0x10,     // Top DICT
        0x00, 0x00, 0x00, 0x00,                                   // String and GlobalSubrs INDEX
        0x00, 0x02, 0x01, 0x01, 0x02, 0x03, 0x0E, 0x0E,           // CharStrings INDEX
        0x00, 0x02, 0x41, 0x42                                    // Format-0 encoding: two codes, one available GID
        ]
    rejected = {}
    discard catch parseCffFont(OverlongCodes) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    var faceData: FaceImpl
    faceData.face.setGlyphCount(1)
    faceData.indexToLocFormat = 2

    var rejected: Swag.Error
    discard catch buildGlyphLocations(ref faceData) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // Short loca offsets must be non-decreasing across the glyph array.
    const Loca: [4] u8 = [0x00, 0x02, 0x00, 0x00]
    var faceData: FaceImpl
    faceData.face.setGlyphCount(1)
    faceData.indexToLocFormat = 0
    faceData.fontData.add(Loca)
    faceData.fontData.add([0x00, 0x00, 0x00, 0x00])
    faceData.tables.add({tag: TAG_LOCA, offset: 0, length: 4})
    faceData.tables.add({tag: TAG_GLYF, offset: 4, length: 4})

    var rejected: Swag.Error
    discard catch buildGlyphLocations(ref faceData) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // The final loca entry cannot extend past the glyf table.
    const Loca: [4] u8 = [0x00, 0x00, 0x00, 0x03]
    var faceData: FaceImpl
    faceData.face.setGlyphCount(1)
    faceData.indexToLocFormat = 0
    faceData.fontData.add(Loca)
    faceData.fontData.add([0x00, 0x00, 0x00, 0x00])
    faceData.tables.add({tag: TAG_LOCA, offset: 0, length: 4})
    faceData.tables.add({tag: TAG_GLYF, offset: 4, length: 4})

    var rejected: Swag.Error
    discard catch buildGlyphLocations(ref faceData) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // The public face loader rejects a descending loca pair before glyph loading.
    var bytes      = loadFontBytes("arial-regular.ttf")
    let locaRecord = parseTestTableRecord(ref bytes, TAG_LOCA)
    let locaOffset = readBigU32(ref bytes, locaRecord + 8)
    let headRecord = parseTestTableRecord(ref bytes, TAG_HEAD)
    let headOffset = readBigU32(ref bytes, headRecord + 8)
    Swag.require(readBigU16(ref bytes, headOffset + 50) == 1)
    writeBigU32(ref bytes, locaOffset + 0, 4)
    writeBigU32(ref bytes, locaOffset + 4, 0)

    var rejected: Swag.Error
    discard catch Face.load(bytes.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // The public face loader rejects a final loca entry beyond glyf's table extent.
    var bytes      = loadFontBytes("arial-regular.ttf")
    let locaRecord = parseTestTableRecord(ref bytes, TAG_LOCA)
    let locaOffset = readBigU32(ref bytes, locaRecord + 8)
    let headRecord = parseTestTableRecord(ref bytes, TAG_HEAD)
    let headOffset = readBigU32(ref bytes, headRecord + 8)
    let maxpRecord = parseTestTableRecord(ref bytes, TAG_MAXP)
    let maxpOffset = readBigU32(ref bytes, maxpRecord + 8)
    let glyfRecord = parseTestTableRecord(ref bytes, TAG_GLYF)
    let glyfLength = readBigU32(ref bytes, glyfRecord + 12)
    let glyphCount = readBigU16(ref bytes, maxpOffset + 4)
    Swag.require(readBigU16(ref bytes, headOffset + 50) == 1)
    writeBigU32(ref bytes, locaOffset + cast(u64, glyphCount) * 4, glyfLength + 1)

    var rejected: Swag.Error
    discard catch Face.load(bytes.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // hhea.numOfLongHorMetrics must name at least one metric and no more than
    // the face's glyph count.
    var bytes      = loadFontBytes("arial-regular.ttf")
    let hheaRecord = parseTestTableRecord(ref bytes, TAG_HHEA)
    let hheaOffset = readBigU32(ref bytes, hheaRecord + 8)
    let maxpRecord = parseTestTableRecord(ref bytes, TAG_MAXP)
    let maxpOffset = readBigU32(ref bytes, maxpRecord + 8)
    let glyphCount = readBigU16(ref bytes, maxpOffset + 4)
    writeBigU16(ref bytes, hheaOffset + 34, 0)

    var rejected: Swag.Error
    discard catch Face.load(bytes.toSlice()) into rejected
    Swag.require(rejected.value() != null)

    bytes = loadFontBytes("arial-regular.ttf")
    let resetHheaRecord = parseTestTableRecord(ref bytes, TAG_HHEA)
    let resetHheaOffset = readBigU32(ref bytes, resetHheaRecord + 8)
    writeBigU16(ref bytes, resetHheaOffset + 34, glyphCount + 1)
    rejected = {}
    discard catch Face.load(bytes.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // Even an optional table the face parser does not otherwise consume must fit
    // within the font before its directory record is accepted.
    var bytes      = loadFontBytes("arial-regular.ttf")
    let dsigRecord = parseTestTableRecord(ref bytes, imageTag('D'_u32, 'S'_u32, 'I'_u32, 'G'_u32))
    writeBigU32(ref bytes, dsigRecord + 8, cast(u32, bytes.count + 1))

    var rejected: Swag.Error
    discard catch Face.load(bytes.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

// The CFF operand pool keeps each operator's slice, including empty operators.
#test
{
    const Dict: [7] u8 = [140, 141, 5, 20, 142, 21, 143]
    let parsed = expect parseCffDict(Dict)
    Swag.require(parsed.value(CFF_OP_FONT_BBOX, 0, -1) == 1)
    Swag.require(parsed.value(CFF_OP_FONT_BBOX, 1, -1) == 2)
    Swag.require(parsed.has(CFF_OP_DEFAULT_WIDTH) and parsed.value(CFF_OP_DEFAULT_WIDTH, 0, -1) == -1)
    Swag.require(parsed.value(CFF_OP_NOMINAL_WIDTH, 0, -1) == 3)
    Swag.require(parsed.operands.count == 3)
}

// Decoding another CFF DICT reuses storage and replaces all previous operands.
#test
{
    const First:  [5] u8 = [140, 141, 5, 143, 20]
    const Second: [2] u8 = [142, 21]
    var dict    = expect parseCffDict(First)
    let address = cast(u64, dict.operands.buffer)
    Swag.require(dict.has(CFF_OP_FONT_BBOX) and dict.has(CFF_OP_DEFAULT_WIDTH))

    expect dict.decode(Second)
    Swag.require(cast(u64, dict.operands.buffer) == address and dict.operands.count == 1)
    Swag.require(not dict.has(CFF_OP_FONT_BBOX) and not dict.has(CFF_OP_DEFAULT_WIDTH))
    Swag.require(dict.value(CFF_OP_NOMINAL_WIDTH, 0, -1) == 3)
}

// A CFF real without its terminating nibble fails instead of reading zero bytes forever.
#test
{
    const UnterminatedReal: [2] u8 = [30, 0x12]
    var rejected: Swag.Error
    discard catch parseCffDict(UnterminatedReal) into rejected
    let error = rejected.value()
    Swag.require(error != null)
}

#test
{
    // CFF real nibble 0xD is reserved and must not be silently skipped.
    const ReservedRealNibble: [2] u8 = [30, 0xDF]
    var rejected: Swag.Error
    discard catch parseCffDict(ReservedRealNibble) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // A CFF real sign is only valid before its mantissa digits.
    const TrailingRealSign: [3] u8 = [30, 0x1E, 0x1F]
    var rejected: Swag.Error
    discard catch parseCffDict(TrailingRealSign) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // A single 0xC nibble introduces the negative exponent in 5E-4.
    const NegativeExponent: [2] u8 = [0x5C, 0x4F]
    let parsed = expect readCffReal(NegativeExponent, 0)
    Swag.require(Math.isEqualEpsilon(parsed.value, 0.0005, 1e-12))

    const RepeatedExponent: [3] u8 = [0x5B, 0xC4, 0xFF]
    var rejected: Swag.Error
    discard catch readCffReal(RepeatedExponent, 0) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // Applying 10^309 directly overflows before the finite 0.1 significand can scale it back.
    const FiniteLargeReal: [4] u8 = [0x0A, 0x1B, 0x30, 0x9F]     // 0.1E309
    let parsed = expect readCffReal(FiniteLargeReal, 0)
    Swag.require(parsed.value > 9.99e307 and parsed.value < 1.01e308)
}

#test
{
    // Fractional zeros and the explicit exponent can cancel even when 0.1-style accumulation underflows.
    const FractionDigits = 400_u64
    var nibbles: Array!{u8}
    nibbles.add(0)
    nibbles.add(0x0A)
    var index = 0_u64
    while index < FractionDigits
    {
        nibbles.add(0)
        index += 1
    }

    nibbles.add(1)
    nibbles.add(0x0B)
    nibbles.add(4)
    nibbles.add(0)
    nibbles.add(1)
    nibbles.add(0x0F)

    var bytes: Array!{u8}
    index = 0
    while index < nibbles.count / 2
    {
        bytes.add((nibbles[index * 2] << 4) | nibbles[index * 2 + 1])
        index += 1
    }

    let parsed = expect readCffReal(bytes.toSlice(), 0)
    Swag.require(Math.isEqualEpsilon(parsed.value, 1.0, 0.000001))
}

#test
{
    // Exponent accumulation must reject values that cannot fit its signed counter.
    const OversizedExponent: [7] u8 = [0x1B, 0x21, 0x47, 0x48, 0x36, 0x48, 0xF0]
    var rejected: Swag.Error
    discard catch readCffReal(OversizedExponent, 0) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // A syntactically valid real whose final value exceeds f64 must fail instead of returning infinity.
    const InfiniteReal: [3] u8 = [0x1B, 0x30, 0x9F]     // 1E309
    var rejected: Swag.Error
    discard catch readCffReal(InfiniteReal, 0) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // Escaped CFF DICT operators require a second byte.
    const TruncatedEscape: [1] u8 = [0x0C]
    var rejected: Swag.Error
    discard catch parseCffDict(TruncatedEscape) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // Compact positive and negative integers require their continuation byte.
    const TruncatedPositive: [1] u8 = [0xF7]
    var rejected: Swag.Error
    discard catch parseCffDict(TruncatedPositive) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    // The 16-bit integer marker requires both bytes of its operand.
    const MissingWord: [1] u8 = [0x1C]
    const ShortWord:   [2] u8 = [0x1C, 0x00]
    var rejected: Swag.Error
    discard catch parseCffDict(MissingWord) into rejected
    Swag.require(rejected.value() != null)

    rejected = {}
    discard catch parseCffDict(ShortWord) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    const TruncatedNegative: [1] u8 = [0xFB]
    var rejected: Swag.Error
    discard catch parseCffDict(TruncatedNegative) into rejected
    Swag.require(rejected.value() != null)
}

#test
{
    var err7Outcome: Swag.Error
    catch checkFaceLoad(BrokenFontBytes) into err7Outcome
    let err7 = err7Outcome.value()
    Swag.require(err7 != null)

    var empty:       Array!{u8}
    var err8Outcome: Swag.Error
    catch checkFaceLoad(empty.toSlice()) into err8Outcome
    let err8 = err8Outcome.value()
    Swag.require(err8 != null)
}

// Separate workers share the first CFF parse and the last face releases it.
#test
{
    // JIT executors run submitted work inline, so a two-worker barrier cannot complete there.
    if Swag.jit()
    {
        return
    }

    let bytes = buildCffExpertEncoding()
    var allocator: Swag.Allocator
    allocator.setup()
    defer allocator.releaseAll()
    let allocatorView: IAllocator = ref allocator
    let baseline = allocator.stats().countAlloc

    var source = FontSource.copy(bytes.toSlice(), allocatorView)
    var ready:   u32
    var tasks:   [2] Swag.Task!{maybe *Face}
    var workers: [2] Swag.Executor
    for ref task, index in tasks
    {
        workers[index].start()
        task.submit(func|source = ref source, ready = ref ready|()->maybe *Face
        {
            discard Atomic.add(ready, 1)
            while Atomic.get(ready) != 2
            {
                Threading.Thread.yield()
            }

            return expect source.loadFace()
        },
                    executor: ref workers[index])
    }

    let first  = unwrap (expect tasks[0].take())
    let second = unwrap (expect tasks[1].take())
    source = {}

    let firstImpl  = expect getFaceImpl(first)
    let secondImpl = expect getFaceImpl(second)
    Swag.require(firstImpl.cffFont() == secondImpl.cffFont())
    Swag.require(firstImpl.cffFont().charStrings.count() == first.glyphCount)
    Swag.require(first.size.metrics.xPpem == second.size.metrics.xPpem)
    expect first.setPixelSize(0, 20)
    Swag.require(first.size.metrics.xPpem != second.size.metrics.xPpem)
    first.destroy()
    second.destroy()
    Swag.require(allocator.stats().countAlloc == baseline)
}

func checkPackedOffsetBoundaries!{width: u8}()
{
    const OffsetCount = 20_u32
    var bytes: [OffsetCount * width] u8
    for offset in OffsetCount
    {
        bytes[offset * width + width - 1] = cast(u8, offset)
    }

    Swag.require(expect validatePackedOffsets!{width}(ref bytes[0], OffsetCount - 1) == OffsetCount - 1)

    // The first two SIMD blocks each ascend internally. The pair between them descends.
    const VectorPairs = width == 2 ? 8 : 4
    let next = (VectorPairs + 1) * width + width - 1
    bytes[next] = VectorPairs - 1
    var rejected: Swag.Error
    discard catch validatePackedOffsets!{width}(ref bytes[0], OffsetCount - 1) into rejected
    Swag.require(not rejected.isEmpty())

    // A descending last offset must also be caught after the SIMD loop.
    bytes[next] = VectorPairs + 1
    bytes[OffsetCount * width - 1] = 0
    rejected    = {}
    discard catch validatePackedOffsets!{width}(ref bytes[0], OffsetCount - 1) into rejected
    Swag.require(not rejected.isEmpty())
}

#test
{
    checkPackedOffsetBoundaries!{2}()
    checkPackedOffsetBoundaries!{3}()
    checkPackedOffsetBoundaries!{4}()
}

// The shared loca scan still has to fit each face's own glyf table.
#test
{
    const Bytes: [8] u8 = [0, 0, 0, 2, 0, 0, 0, 0]
    let source = FontSource.copy(Bytes)
    var whole: FaceImpl
    whole.fontSource = source
    whole.face.setGlyphCount(1)
    whole.tables.add({tag: TAG_LOCA, offset: 0, length: 4})
    whole.tables.add({tag: TAG_GLYF, offset: 4, length: 4})
    expect buildGlyphLocations(ref whole)
    Swag.require(whole.glyphLocations.count == 4)

    var truncated: FaceImpl
    truncated.fontSource = source
    truncated.face.setGlyphCount(1)
    truncated.tables.add({tag: TAG_LOCA, offset: 0, length: 4})
    truncated.tables.add({tag: TAG_GLYF, offset: 4, length: 2})
    var rejected: Swag.Error
    catch buildGlyphLocations(ref truncated) into rejected
    Swag.require(not rejected.isEmpty())
}

#test
{
    var bytes  = loadFontBytes("arial-regular.ttf")
    let tables = readBigU16(ref bytes, 4)
    Swag.require(tables == 25)

    // These optional tables exercise both SIMD lanes and the scalar tail.
    for table in [0_u64, 1, 24]
    {
        let record = 12 + table * 16
        let offset = readBigU32(ref bytes, record + 8)
        let length = readBigU32(ref bytes, record + 12)
        writeBigU32(ref bytes, record + 8, 0xFFFF_FFF8)
        writeBigU32(ref bytes, record + 12, 16)

        var overflowed: Swag.Error
        catch checkFaceLoad(bytes.toSlice()) into overflowed
        Swag.require(overflowed.value() != null)

        writeBigU32(ref bytes, record + 8, cast(u32, bytes.count))
        writeBigU32(ref bytes, record + 12, 1)
        var truncated: Swag.Error
        catch checkFaceLoad(bytes.toSlice()) into truncated
        Swag.require(truncated.value() != null)

        writeBigU32(ref bytes, record + 12, 0)
        expect checkFaceLoad(bytes.toSlice())
        writeBigU32(ref bytes, record + 8, offset)
        writeBigU32(ref bytes, record + 12, length)
    }
}
