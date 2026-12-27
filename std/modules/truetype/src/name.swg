#global #[Swag.StrictSafety, Swag.NeverLocks]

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

// Ranks where a record comes from: Windows first and in English, then Unicode, then Macintosh.
func scoreNameRecord(platformID, encodingID, languageID: u16)->s32
{
    switch platformID
    {
    case 0:
        return 30

    case 1:
        return 10

    case 3:
        let encodingScore = encodingID == 10 ? 20 : encodingID == 1 ? 15 : 0
        let languageScore = languageID == 0x0409 ? 10 : 0
        return 40 + encodingScore + languageScore
    }

    return 0
}

func decodeMacRoman(raw: [..] const u8)->String
{
    var result: #returntype
    for byte in raw
    {
        result.append(cast(rune, byte < 0x80 ? cast(u16, byte) : MacRomanHigh[byte - 0x80]))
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
            fault(.MissingName)
        }

        if not raw.count
        {
            return {}
        }

        var chars: Array!{u16}
        let count = cast(u32, raw.count / 2)
        let words = chars.emplaceInitSlice(count)
        for ref word, index in words
        {
            deref word = Math.readBigEndian!{u16}(raw, cast(u64, index) * 2)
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
        let entry = nameTable[base until base + 8]
        if Math.readBigEndian!{u16}(entry, 6) != nameID
        {
            continue
        }

        let platformID = Math.readBigEndian!{u16}(entry, 0)
        let encodingID = Math.readBigEndian!{u16}(entry, 2)
        let languageID = Math.readBigEndian!{u16}(entry, 4)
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

private func nameOr(name: String, fallback: string)->String => name.isEmpty() ? String.from(fallback) : name

func parseNames(face: *Face, fallbackFamilyName: string) fail
    where ends face.copyright
    where ends face.familyName
    where ends face.designer
    where ends face.styleName
    where ends face.version
{
    let nameTable = try findTableBytes(face, TAG_NAME)
    if not nameTable
    {
        if not fallbackFamilyName.count
        {
            try fault(.MissingName)
        }

        face.setNames(String.from(fallbackFamilyName), DEFAULT_STYLE_NAME)
        return
    }

    let familyName = catch decodeBestName(nameTable, NAME_ID_FAMILY) orelse {}
    let styleName  = catch decodeBestName(nameTable, NAME_ID_STYLE) orelse {}
    face.setNames(nameOr(familyName, fallbackFamilyName.count ? fallbackFamilyName : DEFAULT_FAMILY_NAME),
                  nameOr(styleName, DEFAULT_STYLE_NAME))

    // The descriptive names only inform a reader, so a record that does not decode leaves its
    // name empty rather than refusing a face that renders perfectly well.
    face.setDescription(catch decodeBestName(nameTable, NAME_ID_VERSION) orelse {},
                        catch decodeBestName(nameTable, NAME_ID_DESIGNER) orelse {},
                        catch decodeBestName(nameTable, NAME_ID_COPYRIGHT) orelse {})
}

// Returns the family name one face of a font file declares.
//
// Only the offset table and the 'name' table are read, which is what lets a
// collection be searched for a family without loading each of its faces in turn.
#[Swag.Propagate]
func familyNameIn(data: [..] const u8, faceIndex: u32)->String fail
    where waits
{
    var expanded: Array!{u8}
    let sfnt      = sfntBytes(data, ref expanded)
    let nameTable = nameTableAt(sfnt, findFaceOffset(sfnt, faceIndex))
    return nameOr(decodeBestName(nameTable, NAME_ID_FAMILY), DEFAULT_FAMILY_NAME)
}

private func nameTableAt(data: [..] const u8, faceOffset: u64)->[..] const u8 fail
{
    let table = try findTableAt(data, faceOffset, TAG_NAME)
    if not table
    {
        try fault(.MissingName)
    }

    // "fault" always raises, but nothing marks a fallible call as never returning.
    return unwrap table
}

// The family names a face declares for the other languages of Windows, which that system shows in place of
// the English one. A record that does not decode is left out.
private func localizedFamilyNamesIn(nameTable: [..] const u8, familyName, typographicFamilyName: string)->Array!{String} fail
{
    var result: #returntype
    let stringOffset = try readU16(nameTable, 4)
    for index in try readU16(nameTable, 2)
    {
        let record = 6_u64 + cast(u64, index) * 12
        let nameID = try readU16(nameTable, record + 6)
        if (nameID != NAME_ID_FAMILY and nameID != NAME_ID_TYPOGRAPHIC_FAMILY) or
           (try readU16(nameTable, record)) != 3 or
           (try readU16(nameTable, record + 4)) == 0x0409
        {
            continue
        }

        let name = catch decodeNameRecord(nameTable, stringOffset, record) orelse {}
        if not name.isEmpty() and
           name != familyName and
           name != typographicFamilyName and
           not result.contains(name)
        {
            result.add(name)
        }
    }

    return result
}

// Catalog readers need names and style tables, not a glyph workspace or a copy of the file.
#[Swag.Propagate]
func metadataIn(data: [..] const u8, faceIndex: u32)->FaceMetadata fail
    where waits
{
    var expanded: Array!{u8}
    let sfnt       = sfntBytes(data, ref expanded)
    let faceOffset = findFaceOffset(sfnt, faceIndex)
    let names      = nameTableAt(sfnt, faceOffset)

    var result: FaceMetadata
    result.familyName            = nameOr(decodeBestName(names, NAME_ID_FAMILY), DEFAULT_FAMILY_NAME)
    result.styleName             = nameOr(decodeBestName(names, NAME_ID_STYLE), DEFAULT_STYLE_NAME)
    result.typographicFamilyName = nameOr(decodeBestName(names, NAME_ID_TYPOGRAPHIC_FAMILY), result.familyName)
    result.typographicStyleName  = nameOr(decodeBestName(names, NAME_ID_TYPOGRAPHIC_STYLE), result.styleName)

    result.localizedFamilyNames = localizedFamilyNamesIn(names, result.familyName, result.typographicFamilyName)

    var bold   = result.styleName.contains("Bold")
    var italic = result.styleName.contains("Italic") or result.styleName.contains("Oblique")
    if let head = findTableAt(sfnt, faceOffset, TAG_HEAD)
    {
        let macStyle = readU16(head, 44)
        bold   = bold or (macStyle & 1) != 0
        italic = italic or (macStyle & 2) != 0
    }

    var weight = 0_u16
    if let os2 = findTableAt(sfnt, faceOffset, TAG_OS2)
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

    if let post = findTableAt(sfnt, faceOffset, TAG_POST)
    {
        if post.count < 32
        {
            fault(.InvalidPost)
        }

        result.isFixedPitch       = readU32(post, 12) != 0
        result.italicAngle        = readS32(post, 4)
        result.underlinePosition  = readS16(post, 8)
        result.underlineThickness = readS16(post, 10)
    }

    result.weight = weight >= 1 and weight <= 1000 ? weight : bold ? 700_u16 : 400_u16
    result.style  = styleOf(bold or result.weight >= 700, italic)
    return result
}

// Reads optional identity text separately from the names needed by the system font catalog.
#[Swag.Propagate]
func identityIn(data: [..] const u8, faceIndex: u32)->FaceIdentity fail
    where waits
{
    var expanded: Array!{u8}
    let sfnt       = sfntBytes(data, ref expanded)
    let faceOffset = findFaceOffset(sfnt, faceIndex)

    var result: #returntype
    if let names = catch findTableAt(sfnt, faceOffset, TAG_NAME) orelse null
    {
        result.fullName         = catch decodeBestName(names, NAME_ID_FULL) orelse {}
        result.postScriptName   = catch decodeBestName(names, NAME_ID_POSTSCRIPT) orelse {}
        result.uniqueIdentifier = catch decodeBestName(names, NAME_ID_UNIQUE_IDENTIFIER) orelse {}
        result.manufacturer     = catch decodeBestName(names, NAME_ID_MANUFACTURER) orelse {}
        result.description      = catch decodeBestName(names, NAME_ID_DESCRIPTION) orelse {}
        result.license          = catch decodeBestName(names, NAME_ID_LICENSE) orelse {}
        result.licenseUrl       = catch decodeBestName(names, NAME_ID_LICENSE_URL) orelse {}
    }

    if let os2 = catch findTableAt(sfnt, faceOffset, TAG_OS2) orelse null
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
