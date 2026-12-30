#global #[Swag.StrictSafety]
using Swag, Core

#test
{
    var faceScope: FaceScope
    faceScope.init("arial-regular.ttf")
    let face = unwrap faceScope.face
    let hmtx = expect getTableSlice(face, TAG_HMTX, .MissingHmtx)

    // Query before loading any outline; the active pixel size is irrelevant.
    let glyphA    = face.glyphIndex('A')
    let expectedA = expect readU16(hmtx, cast(u64, glyphA) * 4)
    Swag.require(expect face.getAdvanceWidth(glyphA) == expectedA)
    Swag.require(expect face.getAdvanceWidth(glyphA) > 0)

    // Glyphs after the hhea long-metric run repeat the final advance from hmtx.
    Swag.require(face.glyphCount > face.numLongMetrics)
    let lastGlyph       = face.glyphCount - 1
    let finalLongMetric = cast(u64, face.numLongMetrics - 1) * 4
    let expectedLast    = expect readU16(hmtx, finalLongMetric)
    Swag.require(expect face.getAdvanceWidth(lastGlyph) == expectedLast)

    requireError(try face.getAdvanceWidth(face.glyphCount))
}

private func giveTestAdvances(face: *Face)
{
    var tables: ProgramTables
    tables.advances    = expect buildCharstringMetrics(face)
    face.programTables = Shared!{ProgramTables}.create(#move tables)
}

// CFF and Type 1 advances use the widths their charstrings declare.
#test
{
    const CffIndexBytes: [9] u8 = [
        0, 2, 1, 1, 3, 4,     // Two charstrings with one-byte offsets.
        189, 14, 14]          // Width 50, endchar, then zero-width endchar.

    var cffFace: Face
    cffFace.setGlyphCount(2)
    cffFace.outlineSource = .Cff

    var cff: CffFont
    cff.table       = FontTable.copy(CffIndexBytes)
    cff.charStrings = expect readCffIndex(CffIndexBytes, 0)
    cffFace.cff     = Shared!{CffFont}.create(#move cff)
    giveTestAdvances(ref cffFace)
    Swag.require(expect cffFace.getAdvanceWidth(0) == 50)
    Swag.require(expect cffFace.getAdvanceWidth(1) == 0)

    var type1Face: Face
    type1Face.setGlyphCount(2)
    type1Face.outlineSource = .Type1
    var type1: Type1Font

    var type1Width: Array!{u8}
    type1Width.add(139_u8)     // sidebearing 0
    type1Width.add(189_u8)     // width 50
    type1Width.add(13_u8)      // hsbw
    type1Width.add(14_u8)      // endchar
    type1.charstrings.add(type1.storeCode(type1Width.toSlice(), -1))

    var type1Zero: Array!{u8}
    type1Zero.add(139_u8)     // sidebearing 0
    type1Zero.add(139_u8)     // width 0
    type1Zero.add(13_u8)      // hsbw
    type1Zero.add(14_u8)      // endchar
    type1.charstrings.add(type1.storeCode(type1Zero.toSlice(), -1))

    type1Face.type1 = Shared!{Type1Font}.create(#move type1)
    giveTestAdvances(ref type1Face)
    Swag.require(expect type1Face.getAdvanceWidth(0) == 50)
    Swag.require(expect type1Face.getAdvanceWidth(1) == 0)
}

// OS/2 can ask for its own line metrics. They also serve a face whose `hhea` states none.
#test
{
    var bytes = loadFontBytes("arial-regular.ttf")
    let os2   = cast(u64, readBigU32(ref bytes, parseTestTableRecord(ref bytes, TAG_OS2) + 8))
    let hhea  = cast(u64, readBigU32(ref bytes, parseTestTableRecord(ref bytes, TAG_HHEA) + 8))
    writeBigU16(ref bytes, os2, 4)
    writeBigU16(ref bytes, os2 + 68, 1500)
    writeBigU16(ref bytes, os2 + 70, cast #bit(u16, -500_s16))
    writeBigU16(ref bytes, os2 + 72, 100)
    writeBigU16(ref bytes, os2 + 74, 40_000)
    writeBigU16(ref bytes, os2 + 76, 700)

    func requireLine(bytes: [..] const u8, ascender, descender, height: s16)
    {
        let face = expect Face.load(bytes)
        defer face.destroy()
        Swag.require(face.ascender == ascender and face.descender == descender and face.height == height)
    }

    let selection = readBigU16(ref bytes, os2 + 62)
    let ascender  = cast #bit(s16, readBigU16(ref bytes, hhea + 4))
    let descender = cast #bit(s16, readBigU16(ref bytes, hhea + 6))
    let lineGap   = cast #bit(s16, readBigU16(ref bytes, hhea + 8))
    writeBigU16(ref bytes, os2 + 62, selection & ~0x80_u16)
    requireLine(bytes.toSlice(), ascender, descender, ascender - descender + lineGap)
    writeBigU16(ref bytes, os2 + 62, selection | 0x80_u16)
    requireLine(bytes.toSlice(), 1500, -500, 2100)

    writeBigU16(ref bytes, os2 + 62, selection & ~0x80_u16)
    writeBigU32(ref bytes, hhea + 4, 0)
    requireLine(bytes.toSlice(), 1500, -500, 2100)

    writeBigU32(ref bytes, os2 + 68, 0)
    writeBigU16(ref bytes, os2 + 72, 0)
    requireLine(bytes.toSlice(), Swag.S16.Max, -700, Swag.S16.Max)
}
