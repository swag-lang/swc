#global #[Swag.StrictSafety]
#global private

using Swag, Core

func metadataTableRecord(bytes: *Array!{u8}, tag: u32)->u64
{
    for index in readBigU16(bytes, 4)
    {
        let record = 12_u64 + cast(u64, index) * 16
        if readBigU32(bytes, record) == tag
        {
            return record
        }
    }

    Swag.require(false, "font fixture must contain the requested metadata table")
    return 0
}

// Collection record offsets refer to the original file and the stored checksum stays exact.
#test
{
    var bytes      = buildFontCollection(["arial-regular.ttf", "arial-bold.ttf"])
    let faceOffset = cast(u64, readBigU32(ref bytes, 16))
    let collection = FontSource.copy(bytes.toSlice())
    let dir        = expect collection.sfntTableDirectory(1)
    Swag.require(dir.count and dir.count == readBigU16(ref bytes, faceOffset + 4))
    for record, index in dir
    {
        let position = faceOffset + 12 + index * 16
        Swag.require(record.tag == readBigU32(ref bytes, position))
        Swag.require(record.offset == readBigU32(ref bytes, position + 8))
        Swag.require(record.length == readBigU32(ref bytes, position + 12))
        Swag.require(record.checksum == readBigU32(ref bytes, position + 4))
    }

    writeBigU32(ref bytes, faceOffset + 20, Swag.U32.Max)
    let broken = FontSource.copy(bytes.toSlice())
    requireError(try broken.sfntTableDirectory(1))
}

func writeMetadataU16(bytes: *Array!{u8}, offset: u64, value: u16)
{
    bytes[offset]     = cast(u8, value >> 8)
    bytes[offset + 1] = cast(u8, value & 255)
}

#test
{
    var bytes  = loadFontBytes("arial-regular.ttf")
    let record = metadataTableRecord(ref bytes, TAG_POST)
    let table  = cast(u64, readBigU32(ref bytes, record + 8))

    // Any nonzero post.isFixedPitch value means fixed pitch.
    writeBigU32(ref bytes, table + 12, 2)
    let fixedFace = expect Face.load(bytes.toSlice())
    defer fixedFace.destroy()
    let fixedMetadata = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require(fixedFace.isFixedPitch and fixedMetadata.isFixedPitch)

    writeBigU32(ref bytes, table + 12, 0)
    let proportionalFace = expect Face.load(bytes.toSlice())
    defer proportionalFace.destroy()
    let proportionalMetadata = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require(not proportionalFace.isFixedPitch and not proportionalMetadata.isFixedPitch)
}

#test
{
    var bytes  = loadFontBytes("arial-regular.ttf")
    let record = metadataTableRecord(ref bytes, TAG_POST)
    let table  = cast(u64, readBigU32(ref bytes, record + 8))

    // -12.5 degrees in signed 16.16 form.
    writeBigU32(ref bytes, table + 4, 0xFFF38000)
    let italicFace = expect Face.load(bytes.toSlice())
    defer italicFace.destroy()
    let italicMetadata = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require(italicFace.italicAngle == -819200 and italicMetadata.italicAngle == -819200)

    writeBigU32(ref bytes, table + 4, 0)
    let uprightFace = expect Face.load(bytes.toSlice())
    defer uprightFace.destroy()
    let uprightMetadata = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require(uprightFace.italicAngle == 0 and uprightMetadata.italicAngle == 0)
}

#test
{
    var bytes  = loadFontBytes("arial-regular.ttf")
    let record = metadataTableRecord(ref bytes, TAG_POST)
    let table  = cast(u64, readBigU32(ref bytes, record + 8))

    writeMetadataU16(ref bytes, table + 8, cast(u16, -120_s16))
    writeMetadataU16(ref bytes, table + 10, 50)
    let decoratedFace = expect Face.load(bytes.toSlice())
    defer decoratedFace.destroy()
    let decoratedMetadata = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require(decoratedFace.underlinePosition == -120 and decoratedMetadata.underlinePosition == -120)
    Swag.require(decoratedFace.underlineThickness == 50 and decoratedMetadata.underlineThickness == 50)

    writeMetadataU16(ref bytes, table + 8, 0)
    writeMetadataU16(ref bytes, table + 10, 0)
    let plainFace = expect Face.load(bytes.toSlice())
    defer plainFace.destroy()
    let plainMetadata = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require(plainFace.underlinePosition == 0 and plainMetadata.underlinePosition == 0)
    Swag.require(plainFace.underlineThickness == 0 and plainMetadata.underlineThickness == 0)
}

#test
{
    var bytes  = loadFontBytes("arial-regular.ttf")
    let record = metadataTableRecord(ref bytes, TAG_POST)
    writeBigU32(ref bytes, record, tableTag("xost"))

    let metadata = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require(not metadata.isFixedPitch and metadata.italicAngle == 0)
    Swag.require(metadata.underlinePosition == 0 and metadata.underlineThickness == 0)
    let subset = expect Face.loadSubset(bytes.toSlice(), "Arial")
    defer subset.destroy()
    Swag.require(not subset.isFixedPitch and subset.italicAngle == 0)
    Swag.require(subset.underlinePosition == 0 and subset.underlineThickness == 0)
}

#test
{
    var bytes   = buildFontCollection(["arial-regular.ttf", "arial-bold.ttf"])
    let regular = expect Face.metadataAt(bytes.toSlice(), 0)
    let bold    = expect Face.metadataAt(bytes.toSlice(), 1)
    Swag.require(regular.familyName == "Arial" and bold.familyName == "Arial")
    Swag.require(regular.styleName == "Regular" and bold.styleName == "Bold")
    Swag.require(regular.weight == 400 and bold.weight == 700)
    Swag.require(regular.widthClass == 5 and bold.widthClass == 5)
    Swag.require(regular.style == .None and (bold.style & .Bold) != 0)

    Swag.require(regular.typographicFamilyName == "Arial" and bold.typographicFamilyName == "Arial")
    Swag.require(regular.typographicStyleName == "Regular" and bold.typographicStyleName == "Bold")
    bytes.fill(0)
    bytes.free()
    Swag.require(regular.familyName == "Arial" and bold.styleName == "Bold")
}

#test
{
    var bytes      = loadFontBytes("arial-regular.ttf")
    let os2Record  = metadataTableRecord(ref bytes, TAG_OS2)
    let headRecord = metadataTableRecord(ref bytes, TAG_HEAD)
    let os2        = cast(u64, readBigU32(ref bytes, os2Record + 8))
    let head       = cast(u64, readBigU32(ref bytes, headRecord + 8))
    writeMetadataU16(ref bytes, os2 + 4, 600)
    writeMetadataU16(ref bytes, os2 + 6, 3)
    writeMetadataU16(ref bytes, os2 + 62, 0x200)
    writeMetadataU16(ref bytes, os2 + 8, 0x0204)
    writeMetadataU16(ref bytes, head + 44, 0)
    writeMetadataU16(ref bytes, os2, 0)
    let older = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require((older.style & .Italic) == 0)
    writeMetadataU16(ref bytes, os2, 4)
    let condensed = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require(condensed.weight == 600 and condensed.widthClass == 3 and condensed.embedding == 0x0204)
    Swag.require((condensed.style & .Italic) != 0 and (condensed.style & .Bold) == 0)

    writeMetadataU16(ref bytes, os2 + 4, 1001)
    writeMetadataU16(ref bytes, os2 + 6, 10)
    writeMetadataU16(ref bytes, os2 + 62, 0)
    let invalid = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require(invalid.weight == 400 and invalid.widthClass == 5 and invalid.style == .None)

    writeBigU32(ref bytes, os2Record, 0)
    writeMetadataU16(ref bytes, head + 44, 3)
    let fallback = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require(fallback.weight == 700 and fallback.widthClass == 5)
    Swag.require((fallback.style & .Bold) != 0 and (fallback.style & .Italic) != 0)
}

#test
{
    var bytes = loadFontBytes("arial-regular.ttf")
    requireError(try Face.metadataAt(bytes.toSlice(), 1))

    let os2Record = metadataTableRecord(ref bytes, TAG_OS2)
    writeBigU32(ref bytes, os2Record + 12, 7)
    requireError(try Face.metadataAt(bytes.toSlice(), 0))

    writeBigU32(ref bytes, os2Record, 0)
    let headRecord = metadataTableRecord(ref bytes, TAG_HEAD)
    writeBigU32(ref bytes, headRecord + 12, 45)
    requireError(try Face.metadataAt(bytes.toSlice(), 0))

    requireError(try Face.metadataAt(WoffBytes, 0))
}

// A catalog can inspect metadata even when glyph data is unavailable.
#test
{
    var bytes = loadFontBytes("arial-regular.ttf")
    let glyf  = metadataTableRecord(ref bytes, TAG_GLYF)
    let loca  = metadataTableRecord(ref bytes, TAG_LOCA)
    writeBigU32(ref bytes, glyf, 0)
    writeBigU32(ref bytes, loca, 0)
    let metadata = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require(metadata.familyName == "Arial" and metadata.weight == 400)
    requireError(try checkFaceLoad(bytes.toSlice()))
}

// Typographic records do not replace the legacy names used by the existing Face API.
#test
{
    var bytes  = loadFontBytes("arial-bold.ttf")
    let record = metadataTableRecord(ref bytes, TAG_NAME)
    let table  = cast(u64, readBigU32(ref bytes, record + 8))
    for index in readBigU16(ref bytes, table + 2)
    {
        let nameId = table + 6 + cast(u64, index) * 12 + 6
        let value  = readBigU16(ref bytes, nameId)
        if value == 1
        {
            writeMetadataU16(ref bytes, nameId, 16)
        }
        else if value == 2
        {
            writeMetadataU16(ref bytes, nameId, 17)
        }
    }

    let metadata = expect Face.metadataAt(bytes.toSlice(), 0)
    Swag.require(metadata.familyName == "Unknown" and metadata.styleName == "Regular")
    Swag.require(metadata.typographicFamilyName == "Arial" and metadata.typographicStyleName == "Bold")
    bytes.fill(0)
    bytes.free()
    Swag.require(metadata.typographicFamilyName == "Arial" and metadata.typographicStyleName == "Bold")
}

// Macintosh platform name strings use MacRoman, not UTF-8.
#test
{
    const MacRomanFamily: [13] u8 = [0, 1, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0x8E]
    let family = expect decodeNameRecord(MacRomanFamily, 12, 0)
    Swag.require(family == "é")
}

// Broken display names fall back without preventing a usable face from loading.
#test
{
    var bytes  = loadFontBytes("arial-regular.ttf")
    let record = metadataTableRecord(ref bytes, TAG_NAME)
    let table  = cast(u64, readBigU32(ref bytes, record + 8))
    for index in readBigU16(ref bytes, table + 2)
    {
        let base   = table + 6 + cast(u64, index) * 12
        let nameId = readBigU16(ref bytes, base + 6)
        if nameId == 1 or nameId == 2
        {
            writeMetadataU16(ref bytes, base + 8, 0xFFFF)
        }
    }

    let face = expect Face.load(bytes.toSlice())
    defer face.destroy()
    Swag.require(face.familyName == "Unknown" and face.styleName == "Regular")
}

// Optional records stay tied to their collection member and own their text.
#test
{
    var bytes   = buildFontCollection(["arial-regular.ttf", "arial-bold.ttf"])
    let regular = expect Face.identityAt(bytes.toSlice(), 0)
    let bold    = expect Face.identityAt(bytes.toSlice(), 1)
    bytes.fill(0)
    bytes.free()
    Swag.require(regular.fullName == "Arial" and bold.fullName == "Arial Bold")
    Swag.require(regular.postScriptName == "ArialMT" and bold.postScriptName == "Arial-BoldMT")
    Swag.require(regular.uniqueIdentifier == "Monotype:Arial Regular (Microsoft)")
    Swag.require(regular.manufacturer == "The Monotype Corporation" and regular.vendorId == "TMC ")
    Swag.require(regular.description.isEmpty() and regular.licenseUrl.isEmpty())
    Swag.require(regular.license.contains("Microsoft supplied font"))
}

// A damaged optional name does not hide the rest of the identity or invalidate the face.
#test
{
    var bytes  = loadFontBytes("arial-regular.ttf")
    let record = metadataTableRecord(ref bytes, TAG_NAME)
    let table  = cast(u64, readBigU32(ref bytes, record + 8))
    for index in readBigU16(ref bytes, table + 2)
    {
        let base = table + 6 + cast(u64, index) * 12
        if readBigU16(ref bytes, base + 6) == NAME_ID_POSTSCRIPT
        {
            writeMetadataU16(ref bytes, base + 8, 0xFFFF)
        }
    }

    let os2Record = metadataTableRecord(ref bytes, TAG_OS2)
    let os2       = cast(u64, readBigU32(ref bytes, os2Record + 8))
    bytes[os2 + 58] = 0
    let identity = expect Face.identityAt(bytes.toSlice(), 0)
    Swag.require(identity.postScriptName.isEmpty() and identity.vendorId.isEmpty())
    Swag.require(identity.fullName == "Arial" and not identity.license.isEmpty())
    let face = expect Face.load(bytes.toSlice())
    defer face.destroy()
    Swag.require(face.familyName == "Arial")
}

// A file reader skips the outlines and must describe each face as the complete bytes do.
#test
{
    func check(label: string, bytes: [..] const u8)
    {
        let path = fontTempPath(label, ".ttf")
        defer discard catch File.delete(path)
        discard expect File.writeAllBytes(path, bytes)
        let faces = expect Face.readFileMetadata(path)
        Swag.require(faces.count == expect Face.countFaces(bytes))
        for ref found, index in faces
        {
            let wanted = expect Face.metadataAt(bytes, cast(u32, index))
            Swag.require(found.familyName == wanted.familyName and found.styleName == wanted.styleName)
            Swag.require(found.typographicFamilyName == wanted.typographicFamilyName)
            Swag.require(found.typographicStyleName == wanted.typographicStyleName)
            Swag.require(found.localizedFamilyNames.count == wanted.localizedFamilyNames.count)
            Swag.require(found.weight == wanted.weight and found.widthClass == wanted.widthClass)
            Swag.require(found.embedding == wanted.embedding and found.style == wanted.style)
            Swag.require(found.isFixedPitch == wanted.isFixedPitch and found.italicAngle == wanted.italicAngle)
            Swag.require(found.underlinePosition == wanted.underlinePosition)
            Swag.require(found.underlineThickness == wanted.underlineThickness)
        }
    }

    for name in ["arial-regular.ttf", "arial-bold-italic.ttf", "bungee-color-regular.ttf", "google-colrv1-test-glyphs.ttf", "segoe-ui.ttf"]
    {
        let bytes = loadFontBytes(name)
        check(name, bytes.toSlice())
    }

    let single = loadFontBytes("arial-regular.ttf")
    let woff   = expect buildWoffFont(single.toSlice())
    check("woff", woff.toSlice())
    let collection = buildFontCollection(["arial-regular.ttf", "arial-bold.ttf", "arial-italic.ttf"])
    check("collection", collection.toSlice())
}

// Malformed files fail instead of describing a face.
#test
{
    let path = fontTempPath("broken-metadata", ".ttf")
    defer discard catch File.delete(path)
    requireError(try Face.readFileMetadata(path))

    var bytes = loadFontBytes("arial-regular.ttf")
    for size in [0_u64, 4, 11, 12, 40]
    {
        discard expect File.writeAllBytes(path, bytes.toSlice()[until size])
        requireError(try Face.readFileMetadata(path))
    }

    let record = metadataTableRecord(ref bytes, TAG_NAME)
    writeBigU32(ref bytes, record + 12, Swag.U32.Max)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    requireError(try Face.readFileMetadata(path))

    var collection = buildFontCollection(["arial-regular.ttf", "arial-bold.ttf"])
    writeBigU32(ref collection, 8, Swag.U32.Max)
    discard expect File.writeAllBytes(path, collection.toSlice())
    requireError(try Face.readFileMetadata(path))
    writeBigU32(ref collection, 8, 0)
    discard expect File.writeAllBytes(path, collection.toSlice())
    requireError(try Face.readFileMetadata(path))
}
