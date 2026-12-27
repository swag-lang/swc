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

// Parse x-height / cap-height from OS/2 (version >= 2). Missing or older tables
// leave them at 0, which disables vertical hinting for that face.
func parseOS2(face: *Face) fail
{
    let table = try findTableBytes(face, TAG_OS2)
    if not table or table.count < 90 or peekU16(table, 0) < 2
    {
        return
    }

    face.setVerticalZones(peekS16(table, 86), peekS16(table, 88))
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
// The font's built-in encoding says which glyph each code selects, and StandardEncoding
// says which character that code stands for; together they answer a character lookup
// without inventing a mapping the font never declared.
func buildSyntheticCMap(face: *Face)->HashTable!{u32, u32}
    where locks FontPart
{
    var cmap: #returntype
    for code in 256_u32
    {
        let gid = face.findGlyphByCode(code)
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
    let count = face.outlineSource == .Cff ? face.cffFont().nameCount() : face.type1Font().nameCount()
    for gid in count
    {
        let name  = face.outlineSource == .Cff ? face.cffFont().nameOf(gid) : face.type1Font().nameOf(gid)
        let value = glyphNameRune(name orelse "")
        if value
        {
            cmap.add(cast(u32, value), gid, updateValue: false)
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
    face.setUnderline(cast(s16, -(cast(s32, program.unitsPerEm) / 10)), cast(s16, program.unitsPerEm / 20))
    face.setStyle(styleOf(program.bold, program.italic))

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
    face.lineGap = readS16(hhea, 8)
    face.setHorizontalMetrics(ascender, descender, face.lineGap, readS16(hhea, 10))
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
