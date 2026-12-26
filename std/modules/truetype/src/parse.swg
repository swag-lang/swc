using Swag, Core

func parsePost(faceData: *FaceImpl, allowMissing: bool) fail
    where ends faceData
{
    if allowMissing and not findTable(faceData, TAG_POST).tag
    {
        return
    }

    let postTable = try getTableSlice(faceData, TAG_POST, .MissingPost)
    if postTable.count < 32
    {
        try fault(.InvalidPost)
    }

    let format = try readU32(postTable, 0)
    if format != 0x00010000 and format != 0x00020000 and format != 0x00025000 and format != 0x00030000
    {
        try fault(.PostFormat)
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
    let table = try findTableBytes(faceData, TAG_OS2)
    if not table or table.count < 90 or peekU16(table, 0) < 2
    {
        return
    }

    faceData.xHeight   = peekS16(table, 86)
    faceData.capHeight = peekS16(table, 88)
    faceData.face.setVerticalZones(faceData.xHeight, faceData.capHeight)
}

func validateGlyphEnd(locations: [..] const u8, glyphCount: u32, longFormat: bool)->u64 fail
{
    if longFormat
    {
        return cast(u64, try validatePackedOffsets!{4}(locations, glyphCount))
    }

    return cast(u64, try validatePackedOffsets!{2}(locations, glyphCount)) * 2
}

func buildGlyphLocations(faceData: *FaceImpl) fail
{
    if faceData.indexToLocFormat != 0 and faceData.indexToLocFormat != 1
    {
        try fault(.BrokenTable)
    }

    let loca       = try getTableSlice(faceData, TAG_LOCA, .MissingLoca)
    let glyf       = try getTableSlice(faceData, TAG_GLYF, .MissingTable)
    let glyphCount = faceData.face.glyphCount
    let longFormat = faceData.indexToLocFormat == 1
    let width      = longFormat ? 4_u64 : 2_u64
    let locations  = try getSlice(loca, 0, (cast(u64, glyphCount) + 1) * width)

    let end = try faceData.fontSource.validatedGlyphEnd(locations, glyphCount, longFormat)
    if end > glyf.count
    {
        try fault(.BrokenTable)
    }

    faceData.glyphLocations = locations
    faceData.glyphOutlines  = glyf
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
func buildCharstringMetrics(faceData: *FaceImpl, advances: *Array!{u16}) fail
    where ends advances
{
    let glyphCount = faceData.face.glyphCount
    advances.resize(glyphCount)

    for gid in glyphCount
    {
        let width = faceData.outlineSource == .Cff ? try type2CharstringWidth(faceData.cffFont(), gid) :
                    try type1CharstringWidth(faceData.type1Font(), gid)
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
    let names = faceData.outlineSource == .Cff ? faceData.cffFont().glyphNames.entries.toSlice() :
                faceData.type1Font().glyphNames.toSlice()
    for name, gid in names
    {
        let value = glyphNameRune(name)
        if value
        {
            cmap.add(cast(u32, value), cast(u32, gid), updateValue: false)
        }
    }
}

// Builds a face around a font program that carries no sfnt wrapper.
//
// PDF hands a bare CFF or Type 1 program straight from the file, so every metric an
// OpenType face would read from a table has to come from the program's own header.
func parseProgramFace(faceData: *FaceImpl, fallbackFamilyName: string) fail
{
    let data = faceData.fontBytes()
    var program:    *const ProgramHeader
    var glyphCount: u32
    if faceData.outlineSource == .Cff
    {
        try faceData.loadCff(data)
        let font = faceData.cffFont()
        program    = ref font.header
        glyphCount = font.charStrings.count()
    }
    else
    {
        try faceData.loadType1(data)
        let font = faceData.type1Font()
        program    = ref font.header
        glyphCount = cast(u32, font.charstrings.count)
    }

    faceData.unitsPerEm = program.unitsPerEm
    faceData.face.setGlyphCount(glyphCount)
    faceData.face.setHeader(program.unitsPerEm, program.xMin, program.yMin, program.xMax, program.yMax)
    if not faceData.face.glyphCount
    {
        try fault(.CorruptGlyphs)
    }

    // The design bounding box is the only vertical information such a program states, and
    // it is what a renderer needs a line height for.
    faceData.face.setHorizontalMetrics(program.yMax, program.yMin, 0, program.xMax)

    let familyName = program.fontName.length ? program.fontName :
                     String.from(fallbackFamilyName.count ? fallbackFamilyName : DEFAULT_FAMILY_NAME)
    faceData.face.setNames(familyName, DEFAULT_STYLE_NAME)
    faceData.face.setUnderline(cast(s16, -(cast(s32, program.unitsPerEm) / 10)), cast(s16, program.unitsPerEm / 20))
    faceData.face.setStyle(styleOf(program.bold, program.italic))

    faceData.sharedProgramTables = try faceData.fontSource.cachedProgramTables(faceData)
    if not faceData.sharedProgramTables
    {
        try buildCharstringMetrics(faceData, ref faceData.programTables.advances)
        buildSyntheticCMap(faceData, ref faceData.programTables.cmap)
    }

    faceData.face.initializeRecords()
}

#[Swag.Propagate]
func parseFace(faceData: *FaceImpl, faceIndex: u32, fallbackFamilyName: string = "") fail
{
    let data       = faceData.fontBytes()
    let faceOffset = findFaceOffset(data, faceIndex)

    let numTables = readU16(data, faceOffset + 4)
    let directory = getSlice(data, faceOffset + 12, cast(u64, numTables) * 16)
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

    let head = getTableSlice(faceData, TAG_HEAD, .MissingTable)
    if head.count < 54
    {
        fault(.CorruptHeader)
    }

    faceData.unitsPerEm = readU16(head, 18)
    if faceData.unitsPerEm < 16 or faceData.unitsPerEm > 16_384
    {
        fault(.BrokenTable)
    }

    faceData.face.setHeader(faceData.unitsPerEm, readS16(head, 36), readS16(head, 38), readS16(head, 40), readS16(head, 42))
    faceData.macStyle         = readU16(head, 44)
    faceData.indexToLocFormat = readS16(head, 50)

    let hhea = getTableSlice(faceData, TAG_HHEA, .MissingHhea)
    if hhea.count < 36
    {
        fault(.MissingHhea)
    }

    let ascender  = readS16(hhea, 4)
    let descender = readS16(hhea, 6)
    faceData.lineGap = readS16(hhea, 8)
    faceData.face.setHorizontalMetrics(ascender, descender, faceData.lineGap, readS16(hhea, 10))
    faceData.numLongMetrics = readU16(hhea, 34)

    let maxp = getTableSlice(faceData, TAG_MAXP, .MissingTable)
    if maxp.count < 6
    {
        fault(.MissingTable)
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
                fault(.BrokenTable)
            }

            if font.matrixScale and Math.abs(font.matrixScale * faceData.unitsPerEm - 1.0) > 1e-10
            {
                fault(.Unimplemented)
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

    let bold   = (faceData.macStyle & 0x0001) != 0 or faceData.face.styleName.contains("Bold")
    let italic = (faceData.macStyle & 0x0002) != 0 or faceData.face.styleName.contains("Italic")
    faceData.face.setStyle(styleOf(bold, italic))
    faceData.face.initializeRecords()
}
