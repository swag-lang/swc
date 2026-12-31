#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

// Size of one record of the table directory.
private const FontRecordSize = 16_u64

// Returns whether the file is an sfnt font or a collection of them.
//
// The four spellings of the version are the four families that share the same container: outlines
// as TrueType glyphs, outlines as PostScript curves, an old Apple variant, and a collection.
func isSfntFont(image: *BinaryImage)->bool
{
    image.bigEndian = true
    if image.matches(0, "OTTO") or image.matches(0, "true") or image.matches(0, "ttcf")
    {
        return true
    }

    return image.u32At(0) == 0x00010000
}

// Adds the table directory of a font, and the names the font calls itself by.
func reportSfntFont(image: *BinaryImage, report: *Report)
    where ends report.rows
    where ends report.summary
    where ends report.formatName
{
    // Everything in an sfnt container is big endian, including the collection header.
    image.bigEndian = true

    let texts = texts()
    if image.matches(0, "ttcf")
    {
        reportFontCollection(image, report)
        return
    }

    let names = reportFontTables(image, report, 0, open: true)
    report.formatName = texts.font_Font
    report.summary    = names.isEmpty() ? texts.font_Font : Format.toString("% · %", texts.font_Font, names)
}

// Reports a font collection header and each font it holds, every font collapsed under its own
// group.
private func reportFontCollection(image: *BinaryImage, report: *Report)
{
    let texts = texts()
    let count = cast(u64, image.u32At(8))
    let shown = Math.min(count, ListLimit)
    let total = countText(count, texts.word_Entry, texts.word_Entries)

    report.beginGroup(texts.font_Collection, total, "", offset: 0, length: 12 + count * 4, open: true)
    let version = Format.toString("%.%", image.u16At(4), image.u16At(6))
    report.field(4, 4, texts.fld_Version, version)
    report.numField(8, 4, "numFonts", count)

    for index in shown
    {
        let at = cast(u64, image.u32At(12 + index * 4))
        discard reportFontTables(image, report, at, open: false)
    }

    report.listCut(shown, count)
    report.endGroup()

    report.formatName = texts.font_Collection
    report.summary    = Format.toString("% · %", texts.font_Collection, total)
}

// Adds the tables of the font whose directory starts at `at`, and returns the family it names.
private func reportFontTables(image: *BinaryImage, report: *Report, at: u64, open: bool)->String
{
    let texts = texts()
    let count = cast(u64, image.u16At(at + 4))
    let shown = Math.min(count, ListLimit)
    let total = countText(count, texts.word_Entry, texts.word_Entries)

    var headAt = Swag.U64.Max
    var maxpAt = Swag.U64.Max
    var nameAt = Swag.U64.Max

    report.beginGroup(texts.font_Tables, total, texts.font_TablesDesc, offset: at, length: 12 + count * FontRecordSize, open: open)

    for index in shown
    {
        let entryAt = at + 12 + index * FontRecordSize
        let tag     = image.fixedTextAt(entryAt, 4)
        let tableAt = cast(u64, image.u32At(entryAt + 8))
        let size    = cast(u64, image.u32At(entryAt + 12))
        let stored  = displaySize(size)

        if tag == "head"
        {
            headAt = tableAt
        }
        else if tag == "maxp"
        {
            maxpAt = tableAt
        }
        else if tag == "name"
        {
            nameAt = tableAt
        }

        report.beginGroup(tag, stored, "", offset: tableAt, length: size)
        report.hexField(entryAt + 4, 4, "checkSum", cast(u64, image.u32At(entryAt + 4)))
        report.hexField(entryAt + 8, 4, "offset", tableAt)
        report.sizeField(entryAt + 12, 4, "length", size)
        report.endGroup()
    }

    report.listCut(shown, count)
    report.endGroup()

    if headAt != Swag.U64.Max and image.has(headAt, 54)
    {
        report.numField(headAt + 18, 2, texts.font_UnitsPerEm, cast(u64, image.u16At(headAt + 18)))
        report.hexField(headAt + 44, 2, "macStyle", cast(u64, image.u16At(headAt + 44)))
    }

    if maxpAt != Swag.U64.Max and image.has(maxpAt, 6)
    {
        report.numField(maxpAt + 4, 2, texts.font_Glyphs, cast(u64, image.u16At(maxpAt + 4)))
    }

    if nameAt == Swag.U64.Max
    {
        return {}
    }

    return reportFontNames(image, report, nameAt, open)
}

// Adds the naming table, and returns the family the font calls itself.
private func reportFontNames(image: *BinaryImage, report: *Report, at: u64, open: bool)->String
{
    var result: #returntype

    let texts     = texts()
    let count     = cast(u64, image.u16At(at + 2))
    let stringsAt = at + cast(u64, image.u16At(at + 4))
    let shown     = Math.min(count, ListLimit)
    let total     = countText(count, texts.word_Entry, texts.word_Entries)

    report.beginGroup(texts.font_Names, total, "", offset: at, length: 6 + count * 12, open: open)

    for index in shown
    {
        let entryAt  = at + 6 + index * 12
        let platform = image.u16At(entryAt)
        let nameId   = image.u16At(entryAt + 6)
        let length   = cast(u64, image.u16At(entryAt + 8))
        let valueAt  = stringsAt + cast(u64, image.u16At(entryAt + 10))

        let label = fontNameLabel(nameId)
        if not label.count
        {
            continue
        }

        // The Unicode and Windows platforms record every name in big-endian UTF-16, and the
        // Macintosh one in single bytes; the platform identifier is the only thing that says which.
        let wide = platform == 0 or platform == 3
        let text = wide ? image.wideTextAt(valueAt, length / 2) : image.fixedTextAt(valueAt, length)
        if text.isEmpty()
        {
            continue
        }

        report.field(valueAt, length, label, text)
        if nameId == 1 and result.isEmpty()
        {
            result = text
        }
    }

    report.listCut(shown, count)
    report.endGroup()
    return result
}

// Returns which of the naming table's entries are worth showing, and under what heading.
private func fontNameLabel(nameId: u16)->string
{
    let texts = texts()
    switch nameId
    {
    case 0: return "Copyright"
    case 1: return texts.font_Family
    case 2: return texts.font_Subfamily
    case 4: return texts.font_FullName
    case 5: return texts.font_Version
    case 6: return "PostScript"
    case 8: return "Manufacturer"
    case 9: return "Designer"
    }

    return ""
}
