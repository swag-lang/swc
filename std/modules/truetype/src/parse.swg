#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

func parsePost(face: *Face, allowMissing: bool) fail
    where ends face.postNames
    where locks FontSource
    where ends face.fontSource
{
    if allowMissing and not findTable(face, TAG_POST).tag
    {
        return
    }

    let place     = try getTableRange(face, TAG_POST, .MissingPost)
    let postTable = place.of(face.fontBytes())
    if postTable.count < 32
    {
        try fault(.InvalidPost)
    }

    let format = try readU32(postTable, 0)
    if format != 0x00010000 and format != 0x00020000 and format != 0x00025000 and format != 0x00030000
    {
        try fault(.PostFormat)
    }

    face.setUnderline(try readS16(postTable, 8), try readS16(postTable, 10))
    face.setItalicAngle(try readS32(postTable, 4))
    face.setFixedPitch(try readU32(postTable, 12) != 0)
    if format != 0x00030000
    {
        face.postNames = try face.fontSource.cachedPostNames({face.fontData, place}, face.glyphCount, format)
    }
}

// Reads the line metrics that OS/2 asks to use, and the x-height and cap-height of version 2.
//
// Its line metrics also serve a face whose `hhea` states none: the typographic ones, else those of Windows.
// Missing or older tables leave the heights at 0, which disables vertical hinting for that face.
func parseOS2(face: *Face) fail
{
    const UseTypoMetrics = 0x80_u16
    let table = try findTableBytes(face, TAG_OS2)
    if not table or table.count < 78
    {
        return
    }

    let version = peekU16(table, 0)
    let isBare  = face.ascender == 0 and face.descender == 0
    let isAsked = version >= 4 and (peekU16(table, 62) & UseTypoMetrics) != 0
    if isBare or isAsked
    {
        var ascender  = peekS16(table, 68)
        var descender = peekS16(table, 70)
        if isBare and ascender == 0 and descender == 0
        {
            ascender  = cast(s16, Math.min(cast(s32, peekU16(table, 74)), Swag.S16.Max))
            descender = -cast(s16, Math.min(cast(s32, peekU16(table, 76)), Swag.S16.Max))
        }

        face.setHorizontalMetrics(ascender, descender, peekS16(table, 72), face.maxAdvanceWidth)
    }

    if version >= 2 and table.count >= 90
    {
        face.setVerticalZones(peekS16(table, 86), peekS16(table, 88))
    }
}

func validateGlyphEnd(locations: [..] const u8, glyphCount: u32, longFormat: bool)->u64 fail
{
    if longFormat
    {
        return cast(u64, try validatePackedOffsets!{4}(locations, glyphCount))
    }

    return cast(u64, try validatePackedOffsets!{2}(locations, glyphCount)) * 2
}

func buildGlyphLocations(face: *Face) fail
    where locks FontSource
    where ends face.fontSource
{
    if face.indexToLocFormat != 0 and face.indexToLocFormat != 1
    {
        try fault(.BrokenTable)
    }

    let loca       = try getTableRange(face, TAG_LOCA, .MissingLoca)
    let glyf       = try getTableRange(face, TAG_GLYF, .MissingTable)
    let glyphCount = face.glyphCount
    let longFormat = face.indexToLocFormat == 1
    let width      = longFormat ? 4_u64 : 2_u64
    let locations  = FontRange{loca.offset, (cast(u64, glyphCount) + 1) * width}
    if locations.count > loca.count
    {
        try fault(.BrokenFile)
    }

    let end = try face.fontSource.validatedGlyphEnd(face.fontBytes(), locations, glyphCount, longFormat)
    if end > glyf.count
    {
        try fault(.BrokenTable)
    }

    face.glyphLocations = locations
    face.glyphOutlines  = glyf
}

func styleOf(bold, italic: bool)->StyleFlag
{
    var style = StyleFlag.None
    if bold
    {
        style |= .Bold
    }

    if italic
    {
        style |= .Italic
    }

    return style
}

// Fills the per-glyph advances of a PostScript face from its charstrings.
//
// A bare CFF or Type 1 program ships no `hmtx`, and the advance of a charstring glyph is
// stated inside the charstring itself. Resolving it stops at the first stack-clearing
// operator, so this costs a fraction of interpreting the outline.
func buildCharstringMetrics(face: *Face)->Array!{u16} fail
    where locks FontPart
{
    let glyphCount = face.glyphCount
    var advances: #returntype
    advances.resize(glyphCount)

    for gid in glyphCount
    {
        let width = face.outlineSource == .Cff ? try type2CharstringWidth(face.cffFont(), gid) :
                    try type1CharstringWidth(face.type1Font(), gid)
        advances[gid] = cast(u16, Math.clamp(Math.round(width), 0.0, cast(f64, Swag.U16.Max)))
    }

    return advances
}

// Builds a Unicode map for a font program that ships none of its own.
//
// The name of a glyph says which character it draws. A glyph whose name says nothing keeps the
// character StandardEncoding gives to the code that selects it in the built-in encoding.
func buildSyntheticCMap(face: *Face)->HashTable!{u32, u32}
    where locks FontPart
{
    func nameOf(face: *const Face, gid: u32)->string =>
        (face.outlineSource == .Cff ? face.cffFont().nameOf(gid) : face.type1Font().nameOf(gid)) orelse ""

    var cmap: #returntype
    let count = face.outlineSource == .Cff ? face.cffFont().nameCount() : face.type1Font().nameCount()
    for gid in count
    {
        let value = glyphNameRune(nameOf(face, gid))
        if value
        {
            cmap.add(cast(u32, value), gid, updateValue: false)
        }
    }

    for code in 256_u32
    {
        let gid   = face.findGlyphByCode(code)
        let value = standardEncodingRune(cast(u8, code))
        if gid and value and not glyphNameRune(nameOf(face, gid))
        {
            cmap.add(cast(u32, value), gid, updateValue: false)
        }
    }

    // One name can draw several characters, of which the glyph list keeps a single one.
    const Twins: [10] struct { listed, twin: u32 } = [
        {0x0020, 0x00A0}, {0x002D, 0x00AD}, {0x00B5, 0x03BC}, {0x00AF, 0x02C9},
        {0x03A9, 0x2126}, {0x2206, 0x0394}, {0x2044, 0x2215}, {0x00B7, 0x2219},
        {0x0162, 0x021A}, {0x0163, 0x021B}]
    for pair in Twins
    {
        let gid = cmap.getOrDefault(pair.listed, 0)
        if gid
        {
            cmap.add(pair.twin, gid, updateValue: false)
        }
    }

    return cmap
}

// Builds a face around a font program that carries no sfnt wrapper.
//
// PDF hands a bare CFF or Type 1 program straight from the file, so every metric an
// OpenType face would read from a table has to come from the program's own header.
func parseProgramFace(face: *Face, fallbackFamilyName: string) fail
    where locks FontSource
    where ends face.cff
    where ends face.type1
    where ends face.programTables
    where ends face.familyName
    where ends face.fontSource
    where ends face.styleName
    where ends face.glyph
{
    let data = face.fontBytes()
    var program:    ProgramHeader
    var glyphCount: u32
    if face.outlineSource == .Cff
    {
        face.cff = try face.fontSource.cachedCff(FontTable.whole(face.fontData), false)
        let font = face.cffFont()
        program    = font.header
        glyphCount = font.charStrings.count()
    }
    else
    {
        face.type1 = try face.fontSource.cachedType1(data)
        let font = face.type1Font()
        program    = font.header
        glyphCount = cast(u32, font.charstrings.count)
    }

    face.setGlyphCount(glyphCount)
    face.setHeader(program.unitsPerEm, program.xMin, program.yMin, program.xMax, program.yMax)
    if not face.glyphCount
    {
        try fault(.CorruptGlyphs)
    }

    // The design bounding box is the only vertical information such a program states, and
    // it is what a renderer needs a line height for.
    face.setHorizontalMetrics(program.yMax, program.yMin, 0, program.xMax)

    let familyName = program.fontName.length ? program.fontName :
                     String.from(fallbackFamilyName.count ? fallbackFamilyName : DEFAULT_FAMILY_NAME)
    face.setNames(familyName, DEFAULT_STYLE_NAME)
    face.setUnderline(program.underlinePosition, program.underlineThickness)
    face.setItalicAngle(program.italicAngle)
    face.setFixedPitch(program.isFixedPitch)
    face.setStyle(styleOf(program.bold, program.italicAngle != 0))

    var source = face.fontSource
    face.programTables = try source.cachedProgramTables(face)
    face.initializeRecords()
}

#[Swag.Propagate]
func parseFace(face: *Face, faceIndex: u32, fallbackFamilyName: string = "") fail
    where ends face
    where locks FontSource
{
    let data       = face.fontBytes()
    let faceOffset = findFaceOffset(data, faceIndex)

    let numTables = readU16(data, faceOffset + 4)
    let place     = FontRange.inside(data, faceOffset + 12, cast(u64, numTables) * 16)
    let directory = place.of(data)
    var entry     = 0_u64

    // Widen the packed offsets and lengths before adding the extents.
    let limit     = Math.Simd.splat(data.count)
    var remaining = numTables
    while remaining >= 2
    {
        let first  = Slice.loadAt!{Math.Simd.U32x4}(directory, entry)
        let second = Slice.loadAt!{Math.Simd.U32x4}(directory, entry + 16)
        let fields = Math.bigEndianToNative(Math.Simd.interleaveHigh(first, second))
        let ends   = Math.Simd.widenLow(fields) + Math.Simd.widenHigh(fields)
        if Math.Simd.anyTrue(ends > limit)
        {
            fault(.BrokenFile)
        }

        remaining -= 2
        entry     += 32
    }

    if remaining
    {
        let end = cast(u64, Math.readBigEndian!{u32}(directory, entry + 8)) + Math.readBigEndian!{u32}(directory, entry + 12)
        if end > data.count
        {
            fault(.BrokenFile)
        }
    }

    face.sfntDirectory = place

    var cffTable = findTable(face, TAG_CFF)
    if not cffTable.tag and peekU32(data, faceOffset) == TAG_OTTO
    {
        cffTable = findTable(face, TAG_CFF2)
    }

    let cff2 = cffTable.tag == TAG_CFF2
    if cffTable.tag
    {
        face.outlineSource = .Cff
    }

    let head = getTableSlice(face, TAG_HEAD, .MissingTable)
    if head.count < 54
    {
        fault(.CorruptHeader)
    }

    let unitsPerEm = readU16(head, 18)
    if unitsPerEm < 16 or unitsPerEm > 16_384
    {
        fault(.BrokenTable)
    }

    face.setHeader(unitsPerEm, readS16(head, 36), readS16(head, 38), readS16(head, 40), readS16(head, 42))
    face.macStyle         = readU16(head, 44)
    face.indexToLocFormat = readS16(head, 50)

    let hhea = getTableSlice(face, TAG_HHEA, .MissingHhea)
    if hhea.count < 36
    {
        fault(.MissingHhea)
    }

    let ascender  = readS16(hhea, 4)
    let descender = readS16(hhea, 6)
    face.setHorizontalMetrics(ascender, descender, readS16(hhea, 8), readS16(hhea, 10))
    face.numLongMetrics = readU16(hhea, 34)

    let maxp = getTableSlice(face, TAG_MAXP, .MissingTable)
    if maxp.count < 6
    {
        fault(.MissingTable)
    }

    face.setGlyphCount(readU16(maxp, 4))

    parseHorizontalMetrics(face)
    buildVerticalGlyphMetrics(face)

    // A CFF-flavoured OpenType file keeps its outlines in charstrings, so it has neither
    // `glyf` nor the `loca` index into it; everything else it declares is unchanged.
    if face.outlineSource == .Cff
    {
        let program = FontRange.inside(data, cffTable.offset, cffTable.length)
        face.cff = face.fontSource.cachedCff({face.fontData, program}, cff2)
        if cff2
        {
            let font = face.cffFont()
            if font.charStrings.count() != face.glyphCount
            {
                fault(.BrokenTable)
            }

            if font.matrixScale and Math.abs(font.matrixScale * face.unitsPerEm - 1.0) > 1e-10
            {
                fault(.Unimplemented)
            }
        }
    }
    else
    {
        buildGlyphLocations(face)
    }

    let isSubset = fallbackFamilyName.count != 0
    parseCMap(face, isSubset)
    if not face.hasCMap and face.outlineSource == .Cff and not cff2
    {
        face.programTables = Shared!{ProgramTables}.create(#move ProgramTables{cmap: buildSyntheticCMap(face)})
    }

    parseNames(face, fallbackFamilyName)
    parsePost(face, isSubset or face.outlineSource == .Cff)
    parseKern(face)
    parseGpos(face)
    parseOS2(face)

    let bold   = (face.macStyle & 0x0001) != 0 or face.styleName.contains("Bold")
    let italic = (face.macStyle & 0x0002) != 0 or face.styleName.contains("Italic")
    face.setStyle(styleOf(bold, italic))
    face.initializeRecords()
}
