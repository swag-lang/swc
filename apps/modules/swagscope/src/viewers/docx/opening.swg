#global internal
#global namespace Viewers.Docx

using Core

// The size of the main part from which its opening is read first. A shorter one is projected whole in about the time
// that its opening would take.
private const OpeningSourceSize = 768 * 1024_u64

// The opening holds a few screens of text, or as many paragraphs with little text in them.
private const OpeningTextSize   = 12 * 1024_u64
private const OpeningParagraphs = 200_u64

// The most markup that is read for the opening, and written for it: a page that needs more waits for the whole document.
private const OpeningMarkupSize = 1024 * 1024_u64
private const OpeningHtmlSize   = 224 * 1024_u64

impl Document
{
    // Reads the first screens of a long document as the whole projection writes them, or answers an empty document
    // when the document is short or when what follows can change how its beginning looks.
    func loadOpening(fileName: string)->Document fail
    {
        let archive = try Archive.Zip.load(fileName)
        let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
        let entry   = parts.tryFindEntry("word/document.xml")
        if not entry or entry.uncompressedSize < OpeningSourceSize
        {
            return {}
        }

        let source  = try parts.rawText("word/document.xml", true, 16 * 1024 * 1024)
        let opening = openingMarkup(source)
        if opening.markup.isEmpty() or Swag.isCancelled()
        {
            return {}
        }

        try Package.validatePartXml(opening.markup, texts().err_Invalid, texts().err_TooLarge)
        var result = try Document.project(opening.markup, ref parts, true, opening: true)
        if result.html.count > OpeningHtmlSize or
           (not result.usePaperColors and mayUsePaperColors(source[opening.end to]))
        {
            return {}
        }

        // The page takes the width of the last section.
        let sections = PageLayout.sections(source)
        if sections.count
        {
            let layout = ref sections[sections.count - 1]
            result.pageWidth  = layout.width
            result.pageHeight = layout.height
        }

        return #move result
    }
}

private struct OpeningMarkup
{
    markup: String     // A well-formed main part that holds the opening, or nothing.
    end:    u64        // Where the opening ends in the source.
}

// Cuts the first blocks out of the main part, in the page of the section they belong to.
private func openingMarkup(source: string)->OpeningMarkup
{
    // A sheet that holds notes is measured whole, so the cut then has to leave a complete sheet before it.
    let needsSheet = Utf8.contains(source, "footnoteReference")

    var result:   #returntype
    var scan       = Package.Scanner.create(source)
    var token:    Package.Token
    var elements: Array!{string}
    var text       = 0_u64
    var paragraphs = 0_u64
    var sheetEnds  = false
    while scan.next(ref token) and scan.offset <= OpeningMarkupSize
    {
        switch token.kind
        {
        case .Text:
            text += token.text.count

        case .Start:
            sheetEnds = sheetEnds or endsSheet(ref token)
            if not token.empty
            {
                elements.add(token.name)
            }

        case .End:
            if elements.isEmpty() or elements.back() != token.name
            {
                return result
            }

            discard elements.popBack()
            let isParagraph = token.isElement("p")
            if (not isParagraph and not token.isElement("tbl")) or not holdsBlocks(elements.toSlice())
            {
                continue
            }

            paragraphs += 1
            if (text >= OpeningTextSize or paragraphs >= OpeningParagraphs) and (sheetEnds or not needsSheet)
            {
                result.end    = scan.offset
                result.markup = source[until scan.offset]
                appendClosing(ref result.markup, elements.toSlice(), nextSection(source, scan.offset, elements[0]))
                return result
            }

            // Only a break past the wanted text leaves enough complete sheets.
            sheetEnds = false
        }
    }

    return result
}

// Whether a block inside `elements` belongs to the body itself, possibly through content controls.
private func holdsBlocks(elements: [..] const string)->bool
{
    if elements.count < 2
    {
        return false
    }

    for name, index in elements
    {
        let colon = Utf8.indexOf(name, ':'_rune)
        let local = colon == Swag.U64.Max ? name : name[colon + 1 to]
        switch local
        {
        case "document" where index == 0: continue
        case "body" where index == 1:     continue
        case "sdt", "sdtContent", "customXml" where index > 1: continue
        default: return false
        }
    }

    return true
}

// Whether an element starts a sheet: an authored break, one that the producer saved, or the end of a section.
private func endsSheet(token: *const Package.Token)->bool
{
    return token.isElement("lastRenderedPageBreak") or
           token.isElement("pageBreakBefore") or
           token.isElement("sectPr") or
           (token.isElement("br") and token.attribute("type") == "page")
}

// The properties of the section that goes on at `from`, which the document states where the section ends.
private func nextSection(source: string, from: u64, root: string)->string
{
    let colon  = Utf8.indexOf(root, ':'_rune)
    let prefix = colon == Swag.U64.Max ? "" : root[until colon + 1]
    let start  = Utf8.indexOf(source, Format.toString("<%sectPr", prefix), from)
    if start == Swag.U64.Max
    {
        return ""
    }

    let tagEnd = Utf8.indexOf(source, ">", start)
    if tagEnd == Swag.U64.Max or source[tagEnd - 1] == '/'_u8
    {
        return tagEnd == Swag.U64.Max ? "" : source[start until tagEnd + 1]
    }

    // The record of old properties holds a section of its own.
    let close   = Format.toString("</%sectPr>", prefix)
    var end     = Utf8.indexOf(source, close, start)
    let former  = Format.toString("</%sectPrChange>", prefix)
    let changed = end == Swag.U64.Max ? false : Utf8.contains(source[start until end], Format.toString("<%sectPrChange", prefix).toString())
    if changed
    {
        let formerEnd = Utf8.indexOf(source, former, start)
        end = formerEnd == Swag.U64.Max ? formerEnd : Utf8.indexOf(source, close, formerEnd)
    }

    return end == Swag.U64.Max ? "" : source[start until end + close.count]
}

// Closes the content controls that are open, then the body with the properties of its section, then the part.
private func appendClosing(markup: *String, elements: [..] const string, section: string)
{
    var index = elements.count
    while index
    {
        index -= 1
        if index == 1
        {
            markup.append(section)
        }

        markup.append("</")
        markup.append(elements[index])
        markup.append(">")
    }
}

// Whether the rest of the main part can give the whole document the colors of paper, which its first colored text
// does when the package has no styles.
private func mayUsePaperColors(rest: string)->bool
{
    for name in ["color", "highlight", "shd", "commentRange", "showingPlcHdr", "rPrChange", "ins", "del", "move"]
    {
        if Utf8.contains(rest, Format.toString(":%", name).toString())
        {
            return true
        }
    }

    return false
}
