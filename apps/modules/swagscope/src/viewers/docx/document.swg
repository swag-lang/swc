#global internal
#global namespace Viewers.Docx

using Core

const ReadingPageOpen = "<div class=\"docx-section\""

private enum PageElementSlot
{
    HeaderDefault
    HeaderFirst
    HeaderEven
    FooterDefault
    FooterFirst
    FooterEven
}

struct SectionPageElements
{
    references:     SectionReferences
    markup:         [PageElementSlot.count] String
    sourceSections: [PageElementSlot.count] u64
}

// The default tab stop of the settings part in twips, else the 709 twips with which Writer lays out a document without one.
private func defaultTabStop(path: string, parts: *const Package.PartReader)->s32
{
    if not path.count
    {
        return 709
    }

    var error: Swag.Error
    let source = catch parts.text(path, required: false, limit: 1024 * 1024) into error orelse {}
    var scan   = Package.Scanner.create(source)
    var token: Package.Token
    var depth  = 0_u32
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if depth == 1 and token.isElement("defaultTabStop")
            {
                let value = catch StrConv.toS32(token.attribute("val") orelse "") orelse 0
                return value >= 20 and value <= 31680 ? value : 709
            }

            if not token.empty
            {
                depth += 1
            }
        }
        else if token.kind == .End
        {
            depth -= 1
        }
    }

    return 709
}

// Only the saved document-level switch enables even-page parts. Other settings are inert.
private func evenPageElements(path: string, parts: *const Package.PartReader)->bool fail
{
    if not path.count
    {
        return false
    }

    let source = try parts.text(path, limit: 1024 * 1024)
    var scan   = Package.Scanner.create(source)
    var token: Package.Token
    var depth  = 0_u32
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if not depth and not token.isElement("settings")
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            if depth == 1 and token.isElement("evenAndOddHeaders")
            {
                let value = token.attribute("val") orelse "true"
                if value == "1" or value == "true" or value == "on"
                {
                    return true
                }

                if value == "0" or value == "false" or value == "off"
                {
                    return false
                }

                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            if not token.empty
            {
                depth += 1
            }
        }
        else if token.kind == .End
        {
            depth -= 1
        }
    }

    return false
}

private func readPageElement(id,
                             kind: string,
                             parts: *const Package.PartReader,
                             relationships: [..] const Package.Relationship,
                             styles: *const StyleCatalog,
                             tabStop: s32)->HeaderFooterContent
{
    var result: #returntype
    if not id.count
    {
        return result
    }

    let path = relationshipPart(relationships, id, Format.toString("/%", kind))
    if path.isEmpty()
    {
        result.limited = true
        return result
    }

    var readError: Swag.Error
    let source = catch parts.text(path, required: false, limit: 4 * 1024 * 1024) into readError orelse {}
    if source.isEmpty() or readError.value() != null
    {
        result.limited = true
        return result
    }

    var parseError: Swag.Error
    let content = catch HeaderFooterReader.parseWithStyles(source, styles, tabStop) into parseError orelse {}
    if parseError.value() != null
    {
        result.limited = true
        return result
    }

    return content
}

// Appends `source` to `output` with the running texts of `kind` in the place of their markers.
private func renderPageSlots(output: *String, source, kind: string, sections: [..] const SectionPageElements, hasEvenPages: bool, opening: bool) fail
{
    let prefix = Format.toString("<!--swagscope:docx-%:", kind)
    var total  = 0_u64
    var sectionPageCounts: Array!{u64}
    for section in sections
    {
        discard section
        sectionPageCounts.add(0)
    }

    var scanAt = 0_u64
    while scanAt < source.count
    {
        let found = Utf8.indexOf(source[scanAt to], prefix)
        if found == Swag.U64.Max
        {
            break
        }

        let at        = scanAt + found
        let endOffset = Utf8.indexOf(source[at to], "-->")
        if endOffset == Swag.U64.Max
        {
            break
        }

        let end       = at + endOffset
        let fields    = source[at + prefix.count until end]
        let separator = Utf8.indexOf(fields, ":")
        if separator != Swag.U64.Max
        {
            let sectionIndex = catch StrConv.toU64(fields[0 until separator]) orelse sections.count
            if sectionIndex < sectionPageCounts.count
            {
                sectionPageCounts[sectionIndex] += 1
            }
        }

        total  += 1
        scanAt = end + 3
    }

    var pageStarts: Array!{SectionPageStart}
    var nextPageNumber = 1_u64
    var physicalPages  = 0_u64
    var blankCount     = 0_u64
    for section, index in sections
    {
        let count = sectionPageCounts[index]
        var start: SectionPageStart

        // The break type on sectPr describes how this section begins, even when its
        // properties follow all of its paragraphs. Page-number restarts are independent.
        if count
        {
            let nextIsEven = (physicalPages + 1) % 2 == 0
            start.blankBefore = (section.references.pageParity == .Odd and nextIsEven) or
                                (section.references.pageParity == .Even and not nextIsEven)
            if start.blankBefore
            {
                blankCount     += 1
                physicalPages  += 1
                nextPageNumber += 1
            }
        }

        if section.references.hasPageNumberStart
        {
            nextPageNumber = section.references.pageNumberStart
        }

        start.number        = nextPageNumber
        start.physicalShift = blankCount
        pageStarts.add(start)
        nextPageNumber += count
        physicalPages  += count
    }

    // The number of pages is known once the whole body is read.
    total += blankCount
    let pageCount = opening ? String.from("…") : Format.toString("%", total)
    output.reserve(output.count + source.count + source.count / 16)

    var offset   = 0_u64
    let isHeader = kind == "header"
    while offset < source.count
    {
        let found = Utf8.indexOf(source[offset to], prefix)
        if found == Swag.U64.Max
        {
            output.append(source[offset to])
            break
        }

        let at        = offset + found
        let endOffset = Utf8.indexOf(source[at to], "-->")
        if endOffset == Swag.U64.Max
        {
            output.append(source[offset to])
            break
        }

        let end    = at + endOffset
        let dataAt = at + prefix.count
        let fields = source[dataAt until end]
        let first  = Utf8.indexOf(fields, ":")
        let second = first == Swag.U64.Max ? Swag.U64.Max : Utf8.indexOf(fields[first + 1 to], ":")
        if first == Swag.U64.Max or second == Swag.U64.Max
        {
            output.append(source[offset until end + 3])
            offset = end + 3
            continue
        }

        let secondAt     = first + 1 + second
        let sectionIndex = catch StrConv.toU64(fields[0 until first]) orelse 0
        let sectionPage  = catch StrConv.toU64(fields[first + 1 until secondAt]) orelse 0
        let pageIndex    = catch StrConv.toU64(fields[secondAt + 1 to]) orelse 0
        if sectionIndex < sections.count
        {
            let section    = ref sections[sectionIndex]
            let start      = ref pageStarts[sectionIndex]
            let physical   = pageIndex + start.physicalShift
            let pageNumber = sectionPage ? start.number + sectionPage - 1 : physical
            let region     = source[offset until at]
            if isHeader and sectionPage == 1 and start.blankBefore
            {
                appendParityBlank(output, region, ref section.references.layout)
            }
            else
            {
                output.append(region)
            }

            var variant = isHeader ? PageElementSlot.HeaderDefault : PageElementSlot.FooterDefault
            if section.references.titlePage and sectionPage == 1
            {
                variant = isHeader ? .HeaderFirst : .FooterFirst
            }
            else if hasEvenPages and physical % 2 == 0
            {
                variant = isHeader ? .HeaderEven : .FooterEven
            }

            let slot  = cast(u64, variant)
            let owner = section.sourceSections[slot]
            if owner
            {
                var markup = sections[owner - 1].markup[slot]
                if not markup.isEmpty()
                {
                    markup.replace("{{SWAGSCOPE_PAGE}}", Format.toString("%", pageNumber))
                    markup.replace("{{SWAGSCOPE_NUMPAGES}}", pageCount)
                    output.append(Format.toString("<%>%</%>", kind, markup, kind))
                }
            }

            if output.count > 32 * 1024 * 1024
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }
        }
        else
        {
            output.append(source[offset until at])
        }

        offset = end + 3
    }
}

private struct SectionPageStart
{
    number:        u64
    physicalShift: u64
    blankBefore:   bool
}

private func appendParityBlank(output: *String, beforeHeader: string, layout: *const PageLayout)
{
    let pageAt = Utf8.lastIndexOf(beforeHeader, ReadingPageOpen)
    if pageAt == Swag.U64.Max
    {
        deref output += beforeHeader
        return
    }

    deref output += beforeHeader[0 until pageAt]
    if output.count and not Utf8.endsWith(output.toString(), "<hr>")
    {
        deref output += "<hr>"
    }

    deref output += ReadingPageOpen
    deref output += " data-docx-parity-blank=\"true\" style=\"position:relative;"
    var blank = deref layout
    if blank.height <= 0
    {
        // A section can omit pgSz. The blank must still occupy a sheet in the reader.
        blank.height = 15840
    }

    Package.appendHtmlEscaped(output, blank.css())
    deref output += "\"></div><hr>"
    deref output += beforeHeader[pageAt to]
}

func relationshipPart(relationships: [..] const Package.Relationship, id, kind: string)->String
{
    for relationship in relationships
    {
        if relationship.id == id and Utf8.endsWith(relationship.kind, kind)
        {
            return relationship.path
        }
    }

    return {}
}

// The readable body of one WordprocessingML document.
struct PageLayout
{
    width:        s32
    height:       s32
    marginTop:    s32
    marginRight:  s32
    marginBottom: s32
    marginLeft:   s32
    marginMask:   u8
    linePitch:    s32
}

impl PageLayout
{
    // The first section supplies the opening page before the body is read.
    func firstSection(source: string)->PageLayout fail
    {
        var result: #returntype
        var scan      = Package.Scanner.create(source)
        var token:  Package.Token
        var inSection = false
        scan.skipToTag("sectPr")
        while scan.next(ref token)
        {
            if token.kind == .Start and token.isElement("sectPr")
            {
                inSection = true
            }
            else if inSection and token.kind == .Start
            {
                if token.isElement("pgSz")
                {
                    discard result.readSize(ref token)
                }
                else if token.isElement("pgMar")
                {
                    discard result.readMargins(ref token)
                }
                else if token.isElement("docGrid")
                {
                    discard result.readGrid(ref token)
                }
            }
            else if inSection and token.kind == .End and token.isElement("sectPr")
            {
                return result
            }

            if not inSection
            {
                scan.skipToTag("sectPr")
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return result
    }

    // The pages of the sections in order. A section takes over what it does not state from the one before.
    func sections(source: string)->Array!{PageLayout}
    {
        var result: #returntype
        var layout: PageLayout
        var scan      = Package.Scanner.create(source)
        var token:  Package.Token
        var inSection = false
        var inFormer  = false     // Inside the properties a tracked change replaced.
        for
        {
            if not inSection and not inFormer
            {
                scan.skipToTag("sectPr")
            }

            if not scan.next(ref token)
            {
                break
            }

            if token.kind != .Text and token.isElement("sectPrChange")
            {
                inFormer = token.kind == .Start and not token.empty
            }
            else if inFormer
            {
                continue
            }
            else if token.isElement("sectPr") and token.kind != .Text
            {
                inSection = token.kind == .Start and not token.empty
                if not inSection
                {
                    result.add(layout)
                }
            }
            else if inSection and token.kind == .Start and token.isElement("pgSz")
            {
                discard layout.readSize(ref token)
            }
            else if inSection and token.kind == .Start and token.isElement("pgMar")
            {
                discard layout.readMargins(ref token)
            }
            else if inSection and token.kind == .Start and token.isElement("docGrid")
            {
                discard layout.readGrid(ref token)
            }
        }

        return result
    }

    mtd readSize(token: *const Package.Token)->bool
    {
        let width  = catch StrConv.toS32(token.attribute("w") orelse "") orelse 0
        let height = catch StrConv.toS32(token.attribute("h") orelse "") orelse 0
        if width < 3600 or width > 43200 or height < 3600 or height > 43200
        {
            return false
        }

        .width  = width
        .height = height

        return true
    }

    mtd readMargins(token: *const Package.Token)->bool
    {
        let gutter    = catch StrConv.toS32(token.attribute("gutter") orelse "0") orelse -1
        var supported = gutter == 0

        let names: [4] string = ["top", "right", "bottom", "left"]
        for name, index in names
        {
            let value = catch StrConv.toS32(token.attribute(name) orelse "") orelse -1
            if value < 0 or value > 31680
            {
                supported = false
                continue
            }

            switch index
            {
            case 0: .marginTop = value
            case 1: .marginRight = value
            case 2: .marginBottom = value
            case 3: .marginLeft = value
            }

            .marginMask |= cast(u8, 1 << index)
        }

        return supported
    }

    mtd readGrid(token: *const Package.Token)->bool
    {
        let gridType  = token.attribute("type") orelse "default"
        let linePitch = catch StrConv.toS32(token.attribute("linePitch") orelse "0") orelse -1
        let charSpace = catch StrConv.toS32(token.attribute("charSpace") orelse "0") orelse -1
        if gridType != "default" or linePitch < 0 or linePitch > 31680 or charSpace != 0
        {
            return false
        }

        .linePitch = linePitch

        return true
    }

    mtd const css(footnoteTrack = false)->String
    {
        var result:  #returntype
        let numbers: Globalization.NumberFormatInfo
        if .width > 0
        {
            result += Format.toString("max-width:%px;", numbers.format(cast(f64, .width) / 15, 2))
        }

        if .height > 0
        {
            result += Format.toString("min-height:%px;", numbers.format(cast(f64, .height) / 15, 2))
        }

        if .linePitch > 0
        {
            result += "line-height:"
            result += numbers.format(cast(f64, .linePitch) / 20, 2)
            result += "pt;"
        }

        if .marginMask
        {
            result += "padding:"
            result += numbers.format(cast(f64, .marginTop) / 15, 2)
            result += "px "
            result += numbers.format(cast(f64, .marginRight) / 15, 2)
            result += "px "
            result += numbers.format(cast(f64, .marginBottom) / 15, 2)
            result += "px "
            result += numbers.format(cast(f64, .marginLeft) / 15, 2)
            result += "px;"
        }

        if .width > 0 or .height > 0 or .marginMask
        {
            result += "box-sizing:border-box;"
        }

        if footnoteTrack
        {
            // Reserve a vertical track only on pages that carry notes.
            result += "display:flex;flex-direction:column;"
        }

        if .width > 0
        {
            result += "margin-left:auto;margin-right:auto;"
        }

        return result
    }
}

// The most tracked changes that a document lists.
const MaxChanges = 8192

struct Document
{
    html:                    String     // The reading projection: tracked changes drawn as markup, and listed after the text.
    acceptedHtml:            String     // The projection with every change accepted; empty when the document has none.
    changes:                 Array!{Change}
    changesLimited:          bool
    showingMarkup:           bool = true     // Whether the page draws the tracked changes; it reads the accepted text otherwise.
    currentChange:           u64             // The change the reader last moved to, counted from 1, or 0 for none.
    headerHtml:              String
    footerHtml:              String
    pageWidth:               s32
    pageHeight:              s32
    marginTop:               s32
    marginRight:             s32
    marginBottom:            s32
    marginLeft:              s32
    marginMask:              u8
    paragraphs:              u64
    tables:                  u64
    omittedImages:           u64
    usePaperColors:          bool
    paperColor:              String
    stylesSimplified:        bool
    tableMergesSimplified:   bool
    pageElementsSimplified:  bool
    sectionLayoutSimplified: bool
    footnotesSimplified:     bool
    endnotesSimplified:      bool
    commentsSimplified:      bool
    linksSimplified:         bool
    fieldsSimplified:        bool
    equationsSimplified:     bool     // A formula has parts that read as plain text in place of their layout.
    properties:              Package.DocumentProperties     // What the package says of the document.
    sectionElements:         Array!{SectionPageElements}
}

// Reads only the main part and projects its first completed paragraphs. Package relationships,
// formatting catalogs and embedded resources are unnecessary for a text card.
func loadPreviewHtml(fileName: string)->String fail
{
    if Swag.isCancelled() or (try File.info(fileName)).size > richThumbnailPackageLimit()
    {
        return {}
    }

    let archive = try Archive.Zip.load(fileName)
    if archive.entries.count > 4096
    {
        return {}
    }

    let parts  = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
    let source = try parts.text("word/document.xml", limit: richThumbnailXmlLimit())
    var scan   = Package.Scanner.create(source)
    var token: Package.Token
    var reader = Reader{theme: Package.OfficeTheme.defaults(), textPreview: true}
    while scan.next(ref token)
    {
        if Swag.isCancelled()
        {
            return {}
        }

        reader.readBodyToken(ref token)
        if reader.document.html.count + reader.sectionHtml.count + reader.paragraph.count + reader.run.count > richThumbnailHtmlLimit()
        {
            return {}
        }

        if reader.document.paragraphs >= richThumbnailParagraphLimit() and not reader.inParagraph
        {
            break
        }
    }

    reader.document.html += reader.sectionHtml
    return #move reader.document.html
}

impl Document
{
    mtd const details()->String
    {
        var result = .paragraphs == 1 ? String.from(texts().ui_OneParagraph) : Format.toString(texts().ui_Details, .paragraphs)
        if .tables
        {
            result += .tables == 1 ? String.from(texts().ui_OneTable) : Format.toString(texts().ui_Tables, .tables)
        }

        if .omittedImages
        {
            result += .omittedImages == 1 ? String.from(texts().ui_OneImageOmitted) : Format.toString(texts().ui_ImagesOmitted, .omittedImages)
        }

        if .stylesSimplified
        {
            result += texts().ui_StylesSimplified
        }

        if .tableMergesSimplified
        {
            result += texts().ui_TableMergesSimplified
        }

        if .pageElementsSimplified
        {
            result += texts().ui_PageElementsSimplified
        }

        if .sectionLayoutSimplified
        {
            result += texts().ui_SectionLayoutSimplified
        }

        if .footnotesSimplified
        {
            result += texts().ui_FootnotesSimplified
        }

        if .endnotesSimplified
        {
            result += texts().ui_EndnotesSimplified
        }

        if .commentsSimplified
        {
            result += texts().ui_CommentsSimplified
        }

        if .linksSimplified
        {
            result += texts().ui_LinksSimplified
        }

        if .fieldsSimplified
        {
            result += texts().ui_FieldsSimplified
        }

        if .equationsSimplified
        {
            result += texts().ui_EquationsSimplified
        }

        if .changes.count
        {
            result += .changes.count == 1 ? String.from(texts().ui_OneChange) : Format.toString(texts().ui_Changes, .changes.count)
        }

        return result
    }

    // Reads paragraphs and tables from the main document part without executing embedded content.
    //
    // The reading draws tracked changes as markup. A document that has some also carries the text with every change
    // accepted, which a reader can show instead.
    func load(fileName: string)->Document fail
    {
        var result = try Document.loadProjection(fileName, true)
        if result.changes.count
        {
            var accepted = try Document.loadProjection(fileName, false)
            result.acceptedHtml = #move accepted.html
        }

        return #move result
    }

    func loadProjection(fileName: string, showMarkup: bool)->Document fail
    {
        let archive = try Archive.Zip.load(fileName)
        let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
        let source  = try parts.text("word/document.xml")
        return try Document.project(source, ref parts, showMarkup)
    }

    // Projects the main part of an open package. An `opening` is the beginning of that part alone: the number of
    // its pages is unknown, and what the document lists after its text is left out.
    //
    // A cancelled reading stops early and returns an empty document.
    func project(source: string, parts: *const Package.PartReader, showMarkup: bool, opening = false)->Document fail
    {
        func finishProjection(reader: *Reader, bodySource: string, parts: *const Package.PartReader, relationships: [..] const Package.Relationship, opening: bool) fail
        {
            var scan = Package.Scanner.create(bodySource)
            var token: Package.Token

            reader.defaultTabStop = defaultTabStop(Package.relationshipPath(relationships, "/settings"), parts)
            reader.tableShapes    = scanTableShapes(bodySource)
            reader.sourceText     = bodySource
            reader.unendedFields  = Reader.findUnendedFields(bodySource)
            while scan.next(ref token)
            {
                if token.kind == .End and token.isElement("p") and Swag.isCancelled()
                {
                    reader.document = {}
                    return
                }

                reader.readBodyToken(ref token)

                if reader.document.html.count + reader.sectionHtml.count + reader.paragraph.count + reader.run.count > 32 * 1024 * 1024
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }
            }

            for reference in reader.bookmarkReferences
            {
                var found = false
                for name in reader.bookmarkNames where Utf8.compare(name.toString(), reference.toString()) == 0
                {
                    found = true
                }

                if not found
                {
                    reader.document.linksSimplified = true
                }
            }

            for id in reader.commentRangeStarts
            {
                var found = false
                for end in reader.commentRangeEnds where end == id
                {
                    found = true
                }

                if not found
                {
                    reader.document.commentsSimplified = true
                }
            }

            if scan.damaged or reader.inBody or reader.inParagraph or not reader.document.paragraphs and not reader.document.tables
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            reader.resolveFootnoteReturns()
            if not opening
            {
                reader.document.html += reader.endnotesHtml()
            }

            if reader.endnoteReferences.count
            {
                reader.document.endnotesSimplified = true
            }

            if not opening
            {
                reader.document.html += reader.commentsHtml()
            }

            if reader.showMarkup and not opening
            {
                reader.document.html += changesHtml(reader.document.changes.toSlice())
            }

            if reader.document.html.count > 32 * 1024 * 1024
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            var html: String = "<html>"
            if not reader.headerId.isEmpty()
            {
                let path = relationshipPart(relationships, reader.headerId.toString(), "/header")
                if path.isEmpty()
                {
                    reader.document.pageElementsSimplified = true
                }
                else
                {
                    var readError: Swag.Error
                    let source = catch parts.text(path, required: false, limit: 4 * 1024 * 1024) into readError orelse {}
                    if source.isEmpty() or readError.value() != null
                    {
                        reader.document.pageElementsSimplified = true
                    }
                    else
                    {
                        var parseError: Swag.Error
                        let content = catch HeaderFooterReader.parse(source) into parseError orelse {}
                        if parseError.value() != null
                        {
                            reader.document.pageElementsSimplified = true
                        }
                        else
                        {
                            reader.document.headerHtml = #move content.html
                            reader.document.pageElementsSimplified = reader.document.pageElementsSimplified or content.limited
                        }
                    }
                }
            }

            if not reader.footerId.isEmpty()
            {
                let path = relationshipPart(relationships, reader.footerId.toString(), "/footer")
                if path.isEmpty()
                {
                    reader.document.pageElementsSimplified = true
                }
                else
                {
                    var readError: Swag.Error
                    let source = catch parts.text(path, required: false, limit: 4 * 1024 * 1024) into readError orelse {}
                    if source.isEmpty() or readError.value() != null
                    {
                        reader.document.pageElementsSimplified = true
                    }
                    else
                    {
                        var parseError: Swag.Error
                        let content = catch HeaderFooterReader.parse(source) into parseError orelse {}
                        if parseError.value() != null
                        {
                            reader.document.pageElementsSimplified = true
                        }
                        else
                        {
                            reader.document.footerHtml = #move content.html
                            reader.document.pageElementsSimplified = reader.document.pageElementsSimplified or content.limited
                        }
                    }
                }
            }

            var settingsError: Swag.Error
            let settingsPath = Package.relationshipPath(relationships, "/settings")
            let hasEvenPages = catch evenPageElements(settingsPath, parts) into settingsError orelse false
            reader.document.pageElementsSimplified = reader.document.pageElementsSimplified or settingsError.value() != null

            var sourceSections: [PageElementSlot.count] u64
            for references, sectionIndex in reader.sectionReferences
            {
                var elements = SectionPageElements{references}
                let ids: [PageElementSlot.count] string = [references.headerDefault.toString(), references.headerFirst.toString(), references.headerEven.toString(),
                                                           references.footerDefault.toString(), references.footerFirst.toString(), references.footerEven.toString()]
                for id, slot in ids where id.count
                {
                    // An explicit part replaces its variant even when the new part is empty.
                    let kind = slot < cast(u64, PageElementSlot.FooterDefault) ? "header" : "footer"
                    let part = readPageElement(id, kind, parts, relationships, ref reader.styles, reader.defaultTabStop)
                    elements.markup[slot] = #move part.html
                    sourceSections[slot]  = sectionIndex + 1
                    reader.document.pageElementsSimplified = reader.document.pageElementsSimplified or part.limited
                }

                // Missing references keep the previous owner without copying or decoding its markup again.
                elements.sourceSections = sourceSections
                reader.document.sectionElements.add(#move elements)
            }

            // Writer pads a cell by 108 twips (7.2 px) left and right unless a margin says otherwise.
            var bodyStyle: String
            html += reader.document.usePaperColors ? "<head><style>p,h1,h2,h3,h4,h5,h6{margin:0;font-size:inherit;font-weight:normal}td{padding:0 7.2px}</style></head>" :
                    "<head><style>td{padding:0 7.2px}</style></head>"
            if reader.document.usePaperColors
            {
                let background = reader.document.paperColor.isEmpty() ? String.from("FFFFFF") : reader.document.paperColor
                let rgb        = catch StrConv.toU32(Format.toString("0x%", background)) orelse 0xFFFFFF_u32
                let luma       = ((rgb >> 16) & 255) * 299 + ((rgb >> 8) & 255) * 587 + (rgb & 255) * 114
                bodyStyle += Format.toString("background-color:#%;color:#%;", background, luma < 128000 ? "FFFFFF" : "000000")
            }

            if bodyStyle.isEmpty()
            {
                html += "<body>"
            }
            else
            {
                html += "<body style=\""
                Package.appendHtmlEscaped(ref html, bodyStyle)
                html += "\">"
            }

            var headed: String
            try renderPageSlots(ref headed, reader.document.html, "header", reader.document.sectionElements.toSlice(), hasEvenPages, opening)
            reader.document.html = {}
            try renderPageSlots(ref html, headed, "footer", reader.document.sectionElements.toSlice(), hasEvenPages, opening)
            html += "</body></html>"
            if html.count > 32 * 1024 * 1024
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            reader.document.html = #move html
        }

        let relations = try parts.relationships("word/document.xml")
        var externalRelationships = try parts.externalRelationships("word/document.xml")
        var theme     = Package.OfficeTheme.defaults()
        let themePath = Package.relationshipPath(relations.toSlice(), "/theme")
        var themeError: Swag.Error
        if not themePath.isEmpty()
        {
            theme.read(catch parts.text(themePath, required: false) into themeError orelse {})
        }

        var stylePath      = Package.relationshipPath(relations.toSlice(), "/styles")
        let declaredStyles = not stylePath.isEmpty()
        if stylePath.isEmpty()
        {
            stylePath = "word/styles.xml"
        }

        var styleReadError:  Swag.Error
        let styleSource = catch parts.text(stylePath, required: false, limit: 4 * 1024 * 1024) into styleReadError orelse {}
        var styleParseError: Swag.Error
        var styles      = catch StyleCatalog.parse(styleSource, ref theme) into styleParseError orelse {}
        let limited     = themeError.value() != null or
                          styleReadError.value() != null or
                          styleParseError.value() != null or
                          (declaredStyles and styleSource.isEmpty())
        var numberingPath = Package.relationshipPath(relations.toSlice(), "/numbering")
        if numberingPath.isEmpty()
        {
            numberingPath = "word/numbering.xml"
        }

        var numberingReadError:  Swag.Error
        let numberingSource = catch parts.text(numberingPath, required: false, limit: 4 * 1024 * 1024) into numberingReadError orelse {}
        var numberingParseError: Swag.Error
        var numbering       = catch NumberingCatalog.parse(numberingSource) into numberingParseError orelse {}
        var footnotesPath   = Package.relationshipPath(relations.toSlice(), "/footnotes")
        if footnotesPath.isEmpty()
        {
            footnotesPath = "word/footnotes.xml"
        }

        let settingsPath    = Package.relationshipPath(relations.toSlice(), "/settings")
        var footnotesReadError:         Swag.Error
        let footnotesSource = catch parts.text(footnotesPath, required: false, limit: 4 * 1024 * 1024) into footnotesReadError orelse {}
        var footnoteRelationshipsError: Swag.Error
        var footnoteRelationships:      Array!{Package.ExternalRelationship}
        footnoteRelationships = catch parts.externalRelationships(footnotesPath) into footnoteRelationshipsError orelse footnoteRelationships
        var footnotesParseError: Swag.Error
        var footnotes    = catch FootnoteCatalog.parseWithStyles(footnotesSource, styles, footnoteRelationships.toSlice(), defaultTabStop(settingsPath, parts)) into footnotesParseError orelse {}
        var endnotesPath = Package.relationshipPath(relations.toSlice(), "/endnotes")
        if endnotesPath.isEmpty()
        {
            endnotesPath = "word/endnotes.xml"
        }

        var endnotesReadError:  Swag.Error
        let endnotesSource = catch parts.text(endnotesPath, required: false, limit: 4 * 1024 * 1024) into endnotesReadError orelse {}
        var endnotesParseError: Swag.Error
        var endnotes       = catch EndnoteCatalog.parse(endnotesSource) into endnotesParseError orelse {}
        var commentsPath   = Package.relationshipPath(relations.toSlice(), "/comments")
        if commentsPath.isEmpty()
        {
            commentsPath = "word/comments.xml"
        }

        var commentsReadError:  Swag.Error
        let commentsSource = catch parts.text(commentsPath, required: false, limit: 4 * 1024 * 1024) into commentsReadError orelse {}
        var commentsParseError: Swag.Error
        var comments       = catch CommentCatalog.parse(commentsSource) into commentsParseError orelse {}

        // The threads live in a part of their own. Without it each reply is a comment like the others.
        var threadsError: Swag.Error
        let threadsPath   = Package.relationshipPath(relations.toSlice(), "/commentsExtended")
        let threadsSource = threadsPath.isEmpty() ? String{} : catch parts.text(threadsPath, required: false, limit: 4 * 1024 * 1024) into threadsError orelse {}
        var threadError:  Swag.Error
        catch comments.readThreads(threadsSource) into threadError
        var slideTheme = Pptx.SlideTheme.defaults()
        if not themePath.isEmpty()
        {
            slideTheme.read(catch parts.text(themePath, required: false) orelse {})
        }

        // A chart that cannot be read is named where it stands.
        var charts = catch Pptx.chartsForSlide(source, parts, "word/document.xml", ref slideTheme) orelse {}
        var images = try Package.ImageCatalog.load(parts.fileName,
                                                   parts.archive,
                                                   "word",
                                                   "word/_rels/document.xml.rels",
                                                   texts().err_Invalid,
                                                   texts().err_TooLarge)
        let firstLayout = try PageLayout.firstSection(source)
        var reader      = Reader{showMarkup: showMarkup,
                                 sectionLayout: firstLayout,
                                 sectionLayouts: PageLayout.sections(source),
                                 slideTheme: #move slideTheme, charts: #move charts,
                                 document: Document{usePaperColors: styles.loaded, stylesSimplified: limited},
                                 images: #move images, numbering: #move numbering, footnotes: #move footnotes, endnotes: #move endnotes, comments: #move comments,
                                 externalRelationships: #move externalRelationships,
                                 styles: #move styles, theme: #move theme,
                                 numberingLimited: numberingReadError.value() != null or numberingParseError.value() != null,
                                 footnotesLimited: footnotesReadError.value() != null or
                                                   footnotesParseError.value() != null or
                                                   footnoteRelationshipsError.value() != null,
                                 endnotesLimited: endnotesReadError.value() != null or endnotesParseError.value() != null,
                                 commentsLimited: commentsReadError.value() != null or
                                                  commentsParseError.value() != null or
                                                  threadsError.value() != null or
                                                  threadError.value() != null}
        try finishProjection(ref reader, source, parts, relations.toSlice(), opening)
        if not opening
        {
            reader.document.properties = Package.DocumentProperties.read(parts.fileName, parts.archive)
        }

        return #move reader.document
    }
}
