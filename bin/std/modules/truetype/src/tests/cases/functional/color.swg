#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

func writeColorU16(bytes: *Array!{u8}, offset: u64, value: u16)
{
    bytes[offset]     = cast(u8, value >> 8)
    bytes[offset + 1] = cast(u8, value & 0xFF)
}

func colorTableRecord(bytes: *Array!{u8}, tag: u32)->u64
{
    for index in readBigU16(bytes, 4)
    {
        let record = 12_u64 + cast(u64, index) * 16
        if readBigU32(bytes, record) == tag
        {
            return record
        }
    }

    Swag.require(false, "color fixture must contain the requested table")
    return 0
}

func buildColorFont()->Array!{u8}
{
    var source       = loadFontBytes("arial-regular.ttf")
    let tableCount   = readBigU16(ref source, 4)
    let directoryEnd = 12_u64 + cast(u64, tableCount) * 16

    var result: #returntype
    result.add(Swag.makeSlice(source.buffer, directoryEnd))
    result.resize(directoryEnd + 32)
    result.add(Swag.makeSlice(source.buffer + directoryEnd, source.count - directoryEnd))
    writeColorU16(ref result, 4, tableCount + 2)

    for index in tableCount
    {
        let record = 12_u64 + cast(u64, index) * 16
        writeBigU32(ref result, record + 8, readBigU32(ref result, record + 8) + 32)
    }

    var colr: Array!{u8}
    colr.resize(32)
    writeColorU16(ref colr, 0, 0)       // version
    writeColorU16(ref colr, 2, 1)       // base glyph records
    writeBigU32(ref colr, 4, 14)        // base glyph records offset
    writeBigU32(ref colr, 8, 20)        // layer records offset
    writeColorU16(ref colr, 12, 3)      // layer records
    writeColorU16(ref colr, 14, 36)     // 'A' base glyph
    writeColorU16(ref colr, 16, 0)
    writeColorU16(ref colr, 18, 3)
    writeColorU16(ref colr, 20, 70)
    writeColorU16(ref colr, 22, 0)
    writeColorU16(ref colr, 24, 71)
    writeColorU16(ref colr, 26, 1)
    writeColorU16(ref colr, 28, 72)
    writeColorU16(ref colr, 30, 0xFFFF)     // foreground color

    while (result.count & 3) != 0
    {
        result.add(0)
    }

    let colrOffset = cast(u32, result.count)
    result.add(colr.toSlice())

    var cpal: Array!{u8}
    cpal.resize(32)
    writeColorU16(ref cpal, 0, 0)     // CPAL v0
    writeColorU16(ref cpal, 2, 2)     // entries per palette
    writeColorU16(ref cpal, 4, 2)     // palettes
    writeColorU16(ref cpal, 6, 4)     // color records
    writeBigU32(ref cpal, 8, 16)      // color records offset
    writeColorU16(ref cpal, 12, 0)
    writeColorU16(ref cpal, 14, 2)

    // CPAL records are BGRA; API colors are ARGB.
    cpal[16] = 0x33
    cpal[17] = 0x22
    cpal[18] = 0x11
    cpal[19] = 0xFF
    cpal[20] = 0x66
    cpal[21] = 0x55
    cpal[22] = 0x44
    cpal[23] = 0xFF
    cpal[24] = 0x99
    cpal[25] = 0x88
    cpal[26] = 0x77
    cpal[27] = 0x80
    cpal[28] = 0xCC
    cpal[29] = 0xBB
    cpal[30] = 0xAA
    cpal[31] = 0xFF

    while (result.count & 3) != 0
    {
        result.add(0)
    }

    let cpalOffset = cast(u32, result.count)
    result.add(cpal.toSlice())

    let colrRecord = directoryEnd
    writeBigU32(ref result, colrRecord, TAG_COLR)
    writeBigU32(ref result, colrRecord + 4, 0)
    writeBigU32(ref result, colrRecord + 8, colrOffset)
    writeBigU32(ref result, colrRecord + 12, cast(u32, colr.count))
    let cpalRecord = directoryEnd + 16
    writeBigU32(ref result, cpalRecord, TAG_CPAL)
    writeBigU32(ref result, cpalRecord + 4, 0)
    writeBigU32(ref result, cpalRecord + 8, cpalOffset)
    writeBigU32(ref result, cpalRecord + 12, cast(u32, cpal.count))
    return result
}

func buildTwoBaseColorFont(firstBase, secondBase: u16)->Array!{u8}
{
    var source     = buildColorFont()
    let colrRecord = colorTableRecord(ref source, TAG_COLR)
    let colrOffset = cast(u64, readBigU32(ref source, colrRecord + 8))
    let insertion  = colrOffset + 32

    var result: Array!{u8}
    result.add(Swag.makeSlice(source.buffer, insertion))
    result.resize(insertion + 8)
    result.add(Swag.makeSlice(source.buffer + insertion, source.count - insertion))

    let cpalRecord = colorTableRecord(ref result, TAG_CPAL)
    let cpalOffset = readBigU32(ref result, cpalRecord + 8)
    writeBigU32(ref result, cpalRecord + 8, cpalOffset + 8)

    var layerRecords: Array!{u8}
    layerRecords.add(Swag.makeSlice(result.buffer + colrOffset + 20, 12))
    writeColorU16(ref result, colrOffset + 2, 2)
    writeBigU32(ref result, colrOffset + 8, 26)
    writeColorU16(ref result, colrOffset + 14, firstBase)
    writeColorU16(ref result, colrOffset + 20, secondBase)
    writeColorU16(ref result, colrOffset + 22, 0)
    writeColorU16(ref result, colrOffset + 24, 3)
    Memory.copy(cast(*void, result.storage() + colrOffset + 26),
                cast(*const void, unwrap layerRecords.buffer),
                12)
    writeBigU32(ref result, colrRecord + 12, 38)
    return result
}

func buildCompositeColorFont(firstGlyph, secondGlyph, thirdGlyph: u16)->Array!{u8}
{
    var result     = buildColorFont()
    let colrRecord = colorTableRecord(ref result, TAG_COLR)
    let colrOffset = cast(u64, readBigU32(ref result, colrRecord + 8))
    writeColorU16(ref result, colrOffset + 20, firstGlyph)
    writeColorU16(ref result, colrOffset + 24, secondGlyph)
    writeColorU16(ref result, colrOffset + 28, thirdGlyph)

    let cpalRecord = colorTableRecord(ref result, TAG_CPAL)
    let cpalOffset = cast(u64, readBigU32(ref result, cpalRecord + 8))
    result[cpalOffset + 23] = 0x80     // Palette 0, entry 1 is half-transparent.
    return result
}

func blendExpectedColor(destination, source: u32, coverage: u8)->u32
{
    let sourceAlpha = (((source >> 24) & 255) * cast(u32, coverage) + 127) / 255
    if not sourceAlpha
    {
        return destination
    }

    let destinationAlpha = (destination >> 24) & 255
    let outputAlpha      = sourceAlpha + (destinationAlpha * (255 - sourceAlpha) + 127) / 255
    let sourceRed        = (source >> 16) & 255
    let sourceGreen      = (source >> 8) & 255
    let sourceBlue       = source & 255
    let destinationRed   = (destination >> 16) & 255
    let destinationGreen = (destination >> 8) & 255
    let destinationBlue  = destination & 255

    let red = (sourceRed * sourceAlpha +
               (destinationRed * destinationAlpha * (255 - sourceAlpha) + 127) / 255 + outputAlpha / 2) / outputAlpha
    let green = (sourceGreen * sourceAlpha +
                 (destinationGreen * destinationAlpha * (255 - sourceAlpha) + 127) / 255 + outputAlpha / 2) / outputAlpha
    let blue = (sourceBlue * sourceAlpha +
                (destinationBlue * destinationAlpha * (255 - sourceAlpha) + 127) / 255 + outputAlpha / 2) / outputAlpha
    return (outputAlpha << 24) | (red << 16) | (green << 8) | blue
}

#test
{
    var bytes = buildColorFont()
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()

    let base = face.glyphIndex('A')
    Swag.require(base == 36)

    let palette0 = expect face.getColorLayers(base)
    Swag.require(palette0.count == 3)
    Swag.require(palette0[0].glyphIndex == 70 and palette0[0].paletteIndex == 0)
    Swag.require(palette0[0].argb == 0xFF112233)
    Swag.require(palette0[1].glyphIndex == 71 and palette0[1].paletteIndex == 1)
    Swag.require(palette0[1].argb == 0xFF445566)
    Swag.require(palette0[2].glyphIndex == 72 and not palette0[2].hasColor and palette0[2].argb == 0)

    let palette1 = expect face.getColorLayers(base, 1)
    Swag.require(palette1.count == 3)
    Swag.require(palette1[0].argb == 0x80778899)
    Swag.require(palette1[1].argb == 0xFFAABBCC)
    Swag.require(not palette1[2].hasColor and palette1[2].argb == 0)

    let absent = expect face.getColorLayers(face.glyphIndex('B'))
    Swag.require(absent.isEmpty())

    var invalidGlyph: Swag.Error
    discard catch face.getColorLayers(face.glyphCount) into invalidGlyph
    Swag.require(invalidGlyph.value() != null)
    var invalidPalette: Swag.Error
    discard catch face.getColorLayers(base, 2) into invalidPalette
    Swag.require(invalidPalette.value() != null)
}

#test
{
    let face = expect Face.loadFile(getTestFixturePath("google-colrv1-test-glyphs.ttf"))
    defer face.destroy()

    // Layer order, palette entries, and ARGB values from FreeType 2.14.3.
    let base = face.glyphIndex(cast(rune, 0xF0E00))
    Swag.require(base == 168)
    let glyphIndices       = [176_u32, 175, 174, 173, 172, 171, 170, 5]
    let entryIndices       = [0_u16, 1, 2, 3, 4, 5, 6, 10]
    let colors: [3][8] u32 = [
        [0xFFFF0000, 0xFFFFA500, 0xFFFFFF00, 0xFF008000, 0xFF0000FF, 0xFF4B0082, 0xFFEE82EE, 0xFF000000],
        [0xFF2A294A, 0xFF244163, 0xFF1B6388, 0xFF157DA3, 0xFF0E9AC2, 0xFF05BEE8, 0xFF00D4FF, 0xFF808080],
        [0xFFFC7118, 0xFFFB8115, 0xFFFA9511, 0xFFFAA80D, 0xFFF9BE09, 0xFFF8D304, 0xFFF8E700, 0xFF808080]]
    for palette, paletteIndex in colors
    {
        let layers = expect face.getColorLayers(base, cast(u16, paletteIndex))
        Swag.require(layers.count == 8)
        for layer, index in layers
        {
            Swag.require(layer.glyphIndex == glyphIndices[index])
            Swag.require(layer.paletteIndex == entryIndices[index])
            Swag.require(layer.hasColor and layer.argb == palette[index])
        }
    }

    let paintOnly = face.glyphIndex(cast(rune, 0xF0100))
    Swag.require(paintOnly == 8)
    let noLayers = expect face.getColorLayers(paintOnly)
    Swag.require(noLayers.isEmpty())

    var invalidPalette: Swag.Error
    discard catch face.getColorLayers(base, 3) into invalidPalette
    Swag.require(invalidPalette.value() != null)

    expect face.setPixelSize(0, 48)
    expect face.loadColorGlyph(base, 2)
    let bitmap = ref face.glyph.bitmap
    Swag.require(bitmap.pixelMode == .ColorRgba)
    Swag.require(bitmap.width != 0 and bitmap.rows != 0)
}

#test
{
    // The common v0 fields fit, but the v1 header fields are truncated.
    for tag, index in [TAG_COLR, TAG_CPAL]
    {
        var bytes  = loadFontBytes("google-colrv1-test-glyphs.ttf")
        let record = colorTableRecord(ref bytes, tag)
        writeBigU32(ref bytes, record + 12, index == 0 ? 14 : 18)
        let face = expect Face.load(bytes.toSlice())
        defer face.destroy()

        let base = face.glyphIndex(cast(rune, 0xF0E00))
        var malformed: Swag.Error
        discard catch face.getColorLayers(base) into malformed
        Swag.require(malformed.value() != null)
    }

    var bytes  = loadFontBytes("google-colrv1-test-glyphs.ttf")
    let record = colorTableRecord(ref bytes, TAG_CPAL)
    let offset = readBigU32(ref bytes, record + 8)
    let length = readBigU32(ref bytes, record + 12)
    let metadataOffsets = cast(u64, offset) + 12 + cast(u64, readBigU16(ref bytes, offset + 4)) * 2
    writeBigU32(ref bytes, metadataOffsets, length - 1)
    let face = expect Face.load(bytes.toSlice())
    defer face.destroy()

    let base = face.glyphIndex(cast(rune, 0xF0E00))
    var malformed: Swag.Error
    discard catch face.getColorLayers(base) into malformed
    Swag.require(malformed.value() != null)
}

#test
{
    var bytes = loadFontBytes("arial-regular.ttf")
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()

    let layers = expect face.getColorLayers(face.glyphIndex('A'))
    Swag.require(layers.isEmpty())

    var noColorGlyph: Swag.Error
    discard catch face.loadColorGlyph(face.glyphIndex('A')) into noColorGlyph
    Swag.require(noColorGlyph.value() != null)
}

#test
{
    var bytes      = buildColorFont()
    let colrRecord = colorTableRecord(ref bytes, TAG_COLR)

    // The COLR layer table itself falls beyond the declared table extent.
    writeBigU32(ref bytes, colrRecord + 12, 21)

    let face = expect Face.load(bytes.toSlice())
    defer face.destroy()
    var malformed: Swag.Error
    discard catch face.getColorLayers(36) into malformed
    Swag.require(malformed.value() != null)

    var offsetBytes  = buildColorFont()
    let offsetRecord = colorTableRecord(ref offsetBytes, TAG_COLR)
    let offsetTable  = cast(u64, readBigU32(ref offsetBytes, offsetRecord + 8))
    writeBigU32(ref offsetBytes, offsetTable + 8, 0xFFFF_FFF0)
    let offsetFace = expect Face.load(offsetBytes.toSlice())
    defer offsetFace.destroy()
    var badLayerOffset: Swag.Error
    discard catch offsetFace.getColorLayers(36) into badLayerOffset
    Swag.require(badLayerOffset.value() != null)

    var paletteBytes = buildColorFont()
    let cpalRecord   = colorTableRecord(ref paletteBytes, TAG_CPAL)
    let cpalOffset   = cast(u64, readBigU32(ref paletteBytes, cpalRecord + 8))
    writeColorU16(ref paletteBytes, cpalOffset + 12, 3)
    let paletteFace = expect Face.load(paletteBytes.toSlice())
    defer paletteFace.destroy()
    var badPaletteRange: Swag.Error
    discard catch paletteFace.getColorLayers(36) into badPaletteRange
    Swag.require(badPaletteRange.value() != null)

    var emptyPaletteBytes = buildColorFont()
    let emptyColrRecord   = colorTableRecord(ref emptyPaletteBytes, TAG_COLR)
    let emptyColrOffset   = cast(u64, readBigU32(ref emptyPaletteBytes, emptyColrRecord + 8))
    for index in 3
    {
        writeColorU16(ref emptyPaletteBytes, emptyColrOffset + 22 + cast(u64, index) * 4, 0xFFFF)
    }

    let emptyCpalRecord = colorTableRecord(ref emptyPaletteBytes, TAG_CPAL)
    let emptyCpalOffset = cast(u64, readBigU32(ref emptyPaletteBytes, emptyCpalRecord + 8))
    writeColorU16(ref emptyPaletteBytes, emptyCpalOffset + 12, 3)
    let emptyPaletteFace = expect Face.load(emptyPaletteBytes.toSlice())
    defer emptyPaletteFace.destroy()
    var invalidEmptyPalette: Swag.Error
    discard catch emptyPaletteFace.getColorLayers(36) into invalidEmptyPalette
    Swag.require(invalidEmptyPalette.value() != null)
}

#test
{
    var duplicateBytes = buildTwoBaseColorFont(36, 36)
    let duplicateFace  = expect Face.load(duplicateBytes.toSlice())
    defer duplicateFace.destroy()
    var duplicate: Swag.Error
    discard catch duplicateFace.getColorLayers(36) into duplicate
    Swag.require(duplicate.value() != null)

    var unsortedBytes = buildTwoBaseColorFont(37, 36)
    let unsortedFace  = expect Face.load(unsortedBytes.toSlice())
    defer unsortedFace.destroy()
    var unsorted: Swag.Error
    discard catch unsortedFace.getColorLayers(36) into unsorted
    Swag.require(unsorted.value() != null)
}

#test
{
    let face = expect Face.loadFile(getTestFixturePath("bungee-color-regular.ttf"))
    defer face.destroy()
    Swag.require(face.glyphCount == 868)

    // Several first queries may validate the same immutable directory.
    let letter = face.glyphIndex('A')
    parallel for |face, letter| 16
    {
        let layers = expect face.getColorLayers(letter)
        Swag.require(layers.count == 2)
    }

    // Reference counts and ordered glyph, palette, and ARGB records from FreeType 2.14.3.
    func hashWords(hash: *Hash.Crc64, words: [..] const u32)
    {
        for word in words
        {
            let little = Math.nativeToLittleEndian(word)
            hash.update(Swag.makeSlice(cast([*] const u8, ref little), 4))
        }
    }

    var checksum:   Hash.Crc64
    var layerCount: u32
    for glyph in face.glyphCount
    {
        let layers = expect face.getColorLayers(glyph)
        layerCount += cast(u32, layers.count)
        hashWords(ref checksum, [glyph, cast(u32, layers.count)])
        for layer in layers
        {
            let flags = layer.hasColor ? 1_u32 : 0
            hashWords(ref checksum, [cast(u32, layer.glyphIndex), cast(u32, layer.paletteIndex), layer.argb, flags])
        }
    }

    Swag.require(layerCount == 576)
    Swag.require(checksum.value() == 0x4CCE13FB3B5340F6)
}

#test
{
    // Duplicates inside a block, across blocks, and in the scalar tail all fail.
    for previous in [3_u64, 8, 286]
    {
        var bytes = loadFontBytes("bungee-color-regular.ttf")
        let table = readBigU32(ref bytes, colorTableRecord(ref bytes, TAG_COLR) + 8)
        let bases = cast(u64, table) + readBigU32(ref bytes, table + 4)
        let glyph = readBigU16(ref bytes, bases + previous * 6)
        writeColorU16(ref bytes, bases + (previous + 1) * 6, glyph)
        let face = expect Face.load(bytes.toSlice())
        defer face.destroy()

        let first = readBigU16(ref bytes, bases)
        var malformed: Swag.Error
        discard catch face.getColorLayers(first) into malformed
        Swag.require(malformed.value() != null)
    }
}

#test
{
    var bytes = buildCompositeColorFont(36, 36, 36)
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()
    expect face.setPixelSize(0, 48)

    let base = face.glyphIndex('A')
    expect face.loadGlyph(base, .Render)
    let baseMetrics = face.glyph.metrics
    let baseLeft    = face.glyph.bitmapLeft
    let baseTop     = face.glyph.bitmapTop
    let gray        = face.glyph.bitmap
    Swag.require(gray.pixelMode == .Gray)
    var mask: Array!{u8}
    for row in gray.rows
    {
        mask.add(expect gray.row(row))
    }

    let foreground = 0x8000FF00_u32
    expect face.loadColorGlyph(base, 0, foreground)
    let colorBitmap = face.glyph.bitmap
    Swag.require(face.glyph.index == base)
    Swag.require(face.glyph.metrics.width == baseMetrics.width and face.glyph.metrics.height == baseMetrics.height)
    Swag.require(face.glyph.bitmapLeft == baseLeft and face.glyph.bitmapTop == baseTop)
    Swag.require(colorBitmap.width == gray.width and colorBitmap.rows == gray.rows)
    Swag.require(colorBitmap.pitch == cast(s32, colorBitmap.width * 4))
    Swag.require(colorBitmap.pixelMode == .ColorRgba and colorBitmap.pixelMode.bytesPerPixel() == 4)

    for y in colorBitmap.rows
    {
        let maskRow = cast(u64, y) * colorBitmap.width
        let rgba    = expect colorBitmap.row(y)
        for x in colorBitmap.width
        {
            let coverage = mask[maskRow + x]
            var expected = 0_u32
            expected = blendExpectedColor(expected, 0xFF112233, coverage)
            expected = blendExpectedColor(expected, 0x80445566, coverage)
            expected = blendExpectedColor(expected, foreground, coverage)
            let offset = cast(u64, x) * 4
            let actual = (cast(u32, rgba[offset + 3]) << 24) |
                         (cast(u32, rgba[offset + 0]) << 16) |
                         (cast(u32, rgba[offset + 1]) << 8) |
                         rgba[offset + 2]
            Swag.require(actual == expected)
        }
    }

    expect face.loadColorGlyph(base, 1, foreground)
    let alternate = face.glyph.bitmap
    for y in alternate.rows
    {
        let maskRow = cast(u64, y) * alternate.width
        let rgba    = expect alternate.row(y)
        for x in alternate.width
        {
            let coverage = mask[maskRow + x]
            var expected = 0_u32
            expected = blendExpectedColor(expected, 0x80778899, coverage)
            expected = blendExpectedColor(expected, 0xFFAABBCC, coverage)
            expected = blendExpectedColor(expected, foreground, coverage)
            let offset = cast(u64, x) * 4
            let actual = (cast(u32, rgba[offset + 3]) << 24) |
                         (cast(u32, rgba[offset + 0]) << 16) |
                         (cast(u32, rgba[offset + 1]) << 8) |
                         rgba[offset + 2]
            Swag.require(actual == expected)
        }
    }

    expect face.loadGlyph(base, .Render)
    Swag.require(face.glyph.bitmap.pixelMode == .Gray)
}

#test
{
    var bytes = buildCompositeColorFont(36, 37, 38)
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()
    expect face.setPixelSize(0, 48)

    var hasBounds = false
    var left      = 0
    var right     = 0
    var top       = 0
    var bottom    = 0
    for glyph in [36_u32, 37, 38]
    {
        expect face.loadGlyph(glyph, .Render)
        let bitmap = face.glyph.bitmap
        if not bitmap.width or not bitmap.rows
        {
            continue
        }

        let itemLeft   = face.glyph.bitmapLeft
        let itemRight  = itemLeft + cast(s32, bitmap.width)
        let itemTop    = face.glyph.bitmapTop
        let itemBottom = itemTop - cast(s32, bitmap.rows)
        if not hasBounds
        {
            left      = itemLeft
            right     = itemRight
            top       = itemTop
            bottom    = itemBottom
            hasBounds = true
        }
        else
        {
            left   = Math.min(left, itemLeft)
            right  = Math.max(right, itemRight)
            top    = Math.max(top, itemTop)
            bottom = Math.min(bottom, itemBottom)
        }
    }

    expect face.loadColorGlyph(36, 0)
    let bitmap = face.glyph.bitmap
    Swag.require(hasBounds)
    Swag.require(bitmap.pixelMode == .ColorRgba)
    Swag.require(bitmap.width == cast(u32, right - left) and bitmap.rows == cast(u32, top - bottom))
    Swag.require(face.glyph.bitmapLeft == left and face.glyph.bitmapTop == top)
    Swag.require(face.glyph.index == 36)
}
