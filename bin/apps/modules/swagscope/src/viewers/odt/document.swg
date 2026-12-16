#global internal
#global namespace Viewers.Odt

using Core, Pixel

// A self-contained reading projection of an OpenDocument text package.
struct Document
{
    html:         String
    readingWidth: f32 = 680
    paragraphs:   u64
    tables:       u64
    images:       u64
    omitted:      u64
    simplified:   bool
    properties:   Package.DocumentProperties     // What the package says of the document.
}

private struct Inline
{
    name: String
    run:  Docx.RunFormat
    link: bool
}

private struct Frame
{
    width:       u32
    height:      u32
    description: String
    formula:     String
    paths:       Array!{String}
}

private struct Repeated
{
    start:      u64
    paragraphs: u64
    images:     u64
    omitted:    u64
    count:      u32 = 1
}

private struct Reader
{
    fileName:     string = ""
    late archive: *const Archive.Zip
    styles:       Odf.StyleCatalog
    document:     Document
    paragraph:    String
    tag:          String
    specialText:  String
    specialDepth: u64    = Swag.U64.Max
    specialLabel: String
    runText:      String
    run:          Docx.RunFormat
    inlines:      Array!{Inline}
    frames:       Array!{Frame}
    cells:        Array!{Repeated}
    rows:         Array!{Repeated}
    rowStyles:    Array!{String}      // The style each open row passes to its cells.
    lists:        Array!{bool}
    listNames:    Array!{String}
    titleDepth:   u64    = Swag.U64.Max
    encodedBytes: u64
    formulaParts: u64
    textPreview:  bool
}

private const PreviewStyleLimit = 512_u64

struct Preview
{
    html:        String
    layoutWidth: f32
}

// Projects a bounded portion of Writer's main body and retains an unstyled text fallback.
func loadPreview(fileName: string)->Preview fail
{
    if Swag.isCancelled() or (try File.info(fileName)).size > RichThumbnailPackageLimit
    {
        return {}
    }

    let archive = try Odf.openPackage(fileName, "application/vnd.oasis.opendocument.text", texts().err_Invalid, texts().err_TooLarge, texts().err_Encrypted)
    let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
    let content = try parts.text("content.xml", limit: RichThumbnailXmlLimit)
    var styled  = catch readStyledPreview(content, ref parts) orelse {}
    if styled.layoutWidth > 0
    {
        return #move styled
    }

    var reader: Reader
    reader.archive     = ref archive
    reader.textPreview = true
    var document = try reader.read(content)
    return {html: #move document.html}
}

private func readStyledPreview(content: string, parts: *const Package.PartReader)->Preview fail
{
    var reader: Reader
    reader.archive     = parts.archive
    reader.textPreview = true
    try reader.styles.read(try parts.text("styles.xml", required: false, limit: RichThumbnailXmlLimit))
    try reader.styles.read(content)
    if reader.styles.styles.count > PreviewStyleLimit or Swag.isCancelled()
    {
        return {}
    }

    reader.styles.finish()
    let document = try reader.read(content)
    if document.html.isEmpty() or Swag.isCancelled()
    {
        return {}
    }

    var html = reader.paperHtml(document.html)
    if html.count > RichThumbnailHtmlLimit
    {
        return {}
    }

    return {html: #move html, layoutWidth: reader.styles.page.pageWidthCssPixels()}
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

        if .images
        {
            result += .images == 1 ? String.from(texts().ui_OneImage) : Format.toString(texts().ui_Images, .images)
        }

        if .omitted
        {
            result += .omitted == 1 ? String.from(texts().ui_OneOmitted) : Format.toString(texts().ui_Omitted, .omitted)
        }

        if .simplified
        {
            result += texts().ui_LayoutSimplified
        }

        return result
    }

    func load(fileName: string)->Document fail
    {
        let archive = try Odf.openPackage(fileName, "application/vnd.oasis.opendocument.text", texts().err_Invalid, texts().err_TooLarge, texts().err_Encrypted)
        let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
        let content = try parts.text("content.xml")
        var reader: Reader
        reader.fileName = fileName
        reader.archive  = ref archive
        try reader.styles.read(try parts.text("styles.xml", required: false, limit: 8 * 1024 * 1024))
        try reader.styles.read(content)
        reader.styles.finish()
        var result = try reader.read(content)
        result.properties = Package.DocumentProperties.read(fileName, ref archive)
        return result
    }
}

private impl Reader
{
    mtd checkSize() fail
    {
        let htmlLimit = .textPreview ? RichThumbnailHtmlLimit : 32 * 1024 * 1024_u64
        if .document.html.count + .paragraph.count + .runText.count + .specialText.count > htmlLimit or .document.paragraphs > 100_000
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }
    }

    mtd ensureParagraph()
    {
        if not .tag.isEmpty()
        {
            return
        }

        .tag                 = "p"
        .document.html       += "<p>"
        .run                 = {}
        .run.size            = 24
        .document.simplified = true
    }

    mtd flushRun()
    {
        if .runText.isEmpty()
        {
            return
        }

        var escaped: String
        Package.appendHtmlEscaped(ref escaped, .runText)
        .run.appendHtml(ref .paragraph, escaped)
        .runText.clear()
    }

    mtd appendTrusted(source: string)
    {
        .ensureParagraph()
        .flushRun()
        .run.appendHtml(ref .paragraph, source)
    }

    mtd finishSpecial()
    {
        if .specialText.isEmpty()
        {
            .specialLabel.clear()
            .specialDepth = Swag.U64.Max
            return
        }

        .paragraph += " <small>["
        .paragraph += .specialLabel
        .paragraph += ": "
        Package.appendHtmlEscaped(ref .paragraph, .specialText)
        .paragraph += "]</small>"
        .specialText.clear()
        .specialLabel.clear()
        .specialDepth = Swag.U64.Max
    }

    mtd finishParagraph()
    {
        if .tag.isEmpty() and (not .paragraph.isEmpty() or not .runText.isEmpty())
        {
            .ensureParagraph()
        }

        if .tag.isEmpty()
        {
            return
        }

        .flushRun()
        .document.html       += .paragraph.isEmpty() ? "<br>" : .paragraph.toString()
        .document.html       += Format.toString("</%>", .tag)
        .document.paragraphs += 1
        .paragraph.clear()
        .tag.clear()
        .inlines.clear()
    }

    mtd startParagraph(token: *const Package.Token)
    {
        .finishParagraph()
        let properties = .styles.lookup(token.attribute("style-name") orelse "", .Paragraph)
        .document.simplified = .document.simplified or properties.limited
        .run      = {}
        .run.size = 24
        properties.applyRun(ref .run)
        var level = properties.paragraph.heading()
        if token.isElement("h")
        {
            level = catch StrConv.toU32(token.attribute("outline-level") orelse "1") orelse 1
            level = Math.clamp(level, 1, 6)
        }

        .tag = level ? Format.toString("h%", level) : String.from("p")
        if properties.paragraph.pageBefore == .On and .document.paragraphs
        {
            .document.html += "<hr>"
        }

        var css = properties.paragraph.css()
        css += .run.css()
        if .run.bold == .On
        {
            css += "font-weight:bold;"
        }

        if .run.italic == .On
        {
            css += "font-style:italic;"
        }

        .document.html += Format.toString("<% style=\"", .tag)
        Package.appendHtmlEscaped(ref .document.html, css)
        .document.html += "\">"
    }

    mtd startCell(token: *const Package.Token) fail
    {
        .finishParagraph()
        let repeated = try .repeated(token, "number-columns-repeated")
        .cells.add(repeated)
        let properties  = .styles.lookup(token.attribute("style-name") orelse "", .Cell)
        let columns     = catch StrConv.toU32(token.attribute("number-columns-spanned") orelse "1") orelse 0
        let rows        = catch StrConv.toU32(token.attribute("number-rows-spanned") orelse "1") orelse 0
        let spanning    = columns > 1 or rows > 1
        let repeatedRow = not .rows.isEmpty() and .rows.back().count > 1

        // The reading layout supports up to 64 slots per span. Repeating a merge origin needs
        // a separate placement rule because cloning its markup can overlap adjoining cells.
        let supported = columns and
                        columns <= 64 and
                        rows and
                        rows <= 64 and
                        (not spanning or repeated.count == 1) and
                        (rows <= 1 or not repeatedRow)
        .document.simplified = .document.simplified or properties.limited or not supported
        .document.html       += "<td"
        if supported
        {
            if columns > 1
            {
                .document.html += Format.toString(" colspan=\"%\"", columns)
            }

            if rows > 1
            {
                .document.html += Format.toString(" rowspan=\"%\"", rows)
            }
        }

        .document.html += " style=\""
        Package.appendHtmlEscaped(ref .document.html, properties.cellCss)
        if not .rowStyles.isEmpty()
        {
            Package.appendHtmlEscaped(ref .document.html, .rowStyles.back().toString())
        }

        .document.html += "\">"
    }

    // Each column becomes a column-group entry, in authored order, so the table can lay its
    // columns out by their saved widths.
    mtd readColumn(token: *const Package.Token)
    {
        let properties = .styles.lookup(token.attribute("style-name") orelse "", .Column)
        var count      = catch StrConv.toU32(token.attribute("number-columns-repeated") orelse "1") orelse 1
        if count > 256
        {
            count                = 256
            .document.simplified = true
        }

        .document.simplified = .document.simplified or properties.limited
        .document.html       += "<colgroup>"
        for count
        {
            .document.html += "<col style=\""
            Package.appendHtmlEscaped(ref .document.html, properties.cellCss)
            .document.html += "\">"
        }

        .document.html += "</colgroup>"
    }

    mtd repeated(token: *const Package.Token, attribute: string)->Repeated fail
    {
        var result: #returntype
        result.start      = .document.html.count
        result.paragraphs = .document.paragraphs
        result.images     = .document.images
        result.omitted    = .document.omitted
        result.count      = catch StrConv.toU32(token.attribute(attribute) orelse "1") orelse 0
        if not result.count
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if result.count > 512
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        return result
    }

    mtd repeatContent(item: Repeated) fail
    {
        if item.count <= 1
        {
            return
        }

        let content = String.from(.document.html.toString()[item.start to])
        for item.count - 1
        {
            .document.html += content
            try .checkSize()
        }

        .document.paragraphs += (.document.paragraphs - item.paragraphs) * (item.count - 1)
        .document.images     += (.document.images - item.images) * (item.count - 1)
        .document.omitted    += (.document.omitted - item.omitted) * (item.count - 1)
    }

    mtd image(path: string, width, height: u32, description: string)->String
    {
        return Odf.imageHtml(.fileName, .archive, path, width, height, description, ref .encodedBytes)
    }

    mtd finishFrame()
    {
        if .frames.isEmpty()
        {
            return
        }

        let frame       = .frames.popBack()
        let description = frame.description.isEmpty() ? String.from(texts().ui_ImageDescription) : frame.description
        for path in frame.paths
        {
            let html = .image(path.toString(), frame.width, frame.height, description)
            if html.isEmpty()
            {
                continue
            }

            .appendTrusted(html)
            .document.images += 1
            return
        }

        if not frame.formula.isEmpty()
        {
            .appendTrusted(frame.formula)
            return
        }

        if not frame.paths.isEmpty()
        {
            .runText += texts().ui_ImageOmitted
            .document.omitted += 1
        }
    }

    mtd read(source: string)->Document fail
    {
        .document.html = ""
        var scan    = Package.Scanner.create(source)
        var token: Package.Token
        var depth   = 0_u64
        var body    = Swag.U64.Max
        var skip    = Swag.U64.Max
        var sawBody = false
        while scan.next(ref token)
        {
            if .textPreview and Swag.isCancelled()
            {
                return {}
            }

            if token.kind == .Start
            {
                depth += 1
                if token.isElement("body")
                {
                    body    = depth
                    sawBody = true
                }
                else if skip == Swag.U64.Max and body != Swag.U64.Max
                {
                    if token.isElement("scripts") or
                       token.isElement("script") or
                       token.isElement("event-listeners") or
                       token.isElement("tracked-changes") or
                       token.isElement("binary-data") or
                       (.textPreview and token.isElement("image")) or
                       (token.isElement("section") and (token.attribute("display") == "none" or token.attribute("is-hidden") == "true"))
                    {
                        skip = depth
                    }
                    else if token.isElement("note") or token.isElement("annotation")
                    {
                        if not .textPreview
                        {
                            .flushRun()
                            .specialDepth = depth
                            .specialLabel = token.isElement("note") ? String.from(texts().ui_Footnote) : String.from(texts().ui_Comment)
                        }

                        skip = depth
                    }
                    else if token.isElement("object") or
                            token.isElement("object-ole") or
                            token.isElement("plugin") or
                            token.isElement("applet")
                    {
                        if not .textPreview
                        {
                            if token.isElement("object") and
                               not .frames.isEmpty() and
                               .formulaParts < 512
                            {
                                .formulaParts += 1
                                let parts = Package.PartReader{.fileName, .archive, texts().err_Invalid, texts().err_TooLarge}
                                let frame = .frames.backPtr()
                                if frame.formula.isEmpty()
                                {
                                    frame.formula = inlineMath(ref parts, token.attribute("href") orelse "")
                                }
                            }

                            if .frames.isEmpty() or
                               .frames.back().formula.isEmpty() or
                               not token.isElement("object")
                            {
                                .runText += texts().ui_ObjectOmitted
                                .document.omitted += 1
                            }
                        }

                        skip = depth
                    }
                    else if token.isElement("p") or token.isElement("h")
                    {
                        .startParagraph(ref token)
                    }
                    else if token.isElement("span") or token.isElement("a")
                    {
                        .flushRun()
                        var item       = Inline{name: token.name, run: .run}
                        let properties = .styles.lookup(token.attribute("style-name") orelse "", .Text)
                        properties.applyRun(ref .run)
                        .document.simplified = .document.simplified or properties.limited
                        if token.isElement("a")
                        {
                            let href = token.attribute("href") orelse ""
                            item.link = href.count > 0 and href[0] == '#'_u8
                            if item.link
                            {
                                .paragraph += "<a href=\""
                                Package.appendHtmlEscaped(ref .paragraph, href)
                                .paragraph += "\">"
                            }
                        }

                        .inlines.add(item)
                    }
                    else if token.isElement("line-break")
                    {
                        .appendTrusted("<br>")
                    }
                    else if token.isElement("tab")
                    {
                        .appendTrusted("&emsp;")
                    }
                    else if token.isElement("s")
                    {
                        let count = catch StrConv.toU32(token.attribute("c") orelse "1") orelse 0
                        if count > 8192
                        {
                            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                        }

                        for count
                        {
                            .runText += "\u00A0"
                        }
                    }
                    else if token.isElement("bookmark") or token.isElement("bookmark-start")
                    {
                        .flushRun()
                        .paragraph += "<a id=\""
                        Package.appendHtmlEscaped(ref .paragraph, token.attribute("name") orelse "")
                        .paragraph += "\"></a>"
                    }
                    else if token.isElement("frame")
                    {
                        var frame: Frame
                        if (token.attribute("anchor-type") orelse "as-char") != "as-char"
                        {
                            .document.simplified = true
                        }

                        let width  = Odf.points(token.attribute("width") orelse "")
                        let height = Odf.points(token.attribute("height") orelse "")
                        if width.valid and height.valid and width.value > 0 and height.value > 0
                        {
                            frame.width  = cast(u32, Math.round(width.value * 4 / 3))
                            frame.height = cast(u32, Math.round(height.value * 4 / 3))
                        }

                        .frames.add(frame)
                    }
                    else if token.isElement("image")
                    {
                        let href = String.from(token.attribute("href") orelse "")
                        if .frames.isEmpty()
                        {
                            let html = .image(href, 0, 0, texts().ui_ImageDescription)
                            if html.isEmpty()
                            {
                                .runText += texts().ui_ImageOmitted
                                .document.omitted += 1
                            }
                            else
                            {
                                .appendTrusted(html)
                                .document.images += 1
                            }
                        }
                        else
                        {
                            if .frames.backPtr().paths.count >= 8
                            {
                                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                            }

                            .frames.backPtr().paths.add(href)
                        }
                    }
                    else if token.isElement("title") or token.isElement("desc")
                    {
                        if not .frames.isEmpty()
                        {
                            .titleDepth = depth
                        }
                    }
                    else if token.isElement("table")
                    {
                        .finishParagraph()
                        let properties = .styles.lookup(token.attribute("style-name") orelse "", .Table)
                        .document.html += "<table style=\""
                        Package.appendHtmlEscaped(ref .document.html, properties.cellCss)
                        .document.html       += "\">"
                        .document.tables     += 1
                        .document.simplified = .document.simplified or properties.limited
                    }
                    else if token.isElement("table-column")
                    {
                        .readColumn(ref token)
                    }
                    else if token.isElement("table-row")
                    {
                        .finishParagraph()
                        let properties = .styles.lookup(token.attribute("style-name") orelse "", .Row)
                        .rows.add(try .repeated(ref token, "number-rows-repeated"))
                        .rowStyles.add(properties.cellCss)
                        .document.simplified = .document.simplified or properties.limited
                        .document.html       += "<tr>"
                    }
                    else if token.isElement("table-cell")
                    {
                        try .startCell(ref token)
                    }
                    else if token.isElement("covered-table-cell")
                    {
                        // The spanning origin represents the occupied slot. Covered cells may
                        // retain saved content for later editing, which is hidden in Writer.
                        skip = depth
                    }
                    else if token.isElement("list")
                    {
                        .finishParagraph()
                        var name = String.from(token.attribute("style-name") orelse "")
                        if name.isEmpty() and not .listNames.isEmpty()
                        {
                            name = .listNames.back()
                        }

                        let kind     = .styles.lists.tryFind(name)
                        let numbered = kind and kind.value
                        .lists.add(numbered)
                        .listNames.add(name)
                        .document.html += numbered ? "<ol>" : "<ul>"
                        if token.attribute("continue-list") != null or token.attribute("continue-numbering") == "true"
                        {
                            .document.simplified = true
                        }
                    }
                    else if token.isElement("list-item")
                    {
                        .finishParagraph()
                        .document.html += "<li>"
                    }
                }
            }
            else if token.kind == .Text and .specialDepth != Swag.U64.Max
            {
                .specialText += token.text
                if .specialText.count > 8192
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }
            }
            else if token.kind == .Text and body != Swag.U64.Max and skip == Swag.U64.Max
            {
                if .titleDepth != Swag.U64.Max and not .frames.isEmpty()
                {
                    .frames.backPtr().description += token.text
                    if .frames.backPtr().description.count > 1024
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                    }
                }
                else if not .tag.isEmpty()
                {
                    .runText += token.text
                }
            }

            if token.kind == .End or token.empty
            {
                if skip == depth
                {
                    if .specialDepth == depth
                    {
                        .finishSpecial()
                    }

                    skip = Swag.U64.Max
                }
                else if skip == Swag.U64.Max and body != Swag.U64.Max
                {
                    if token.isElement("p") or token.isElement("h")
                    {
                        .finishParagraph()
                    }
                    else if (token.isElement("span") or token.isElement("a")) and not .inlines.isEmpty()
                    {
                        .flushRun()
                        let item = .inlines.popBack()
                        if item.link
                        {
                            .paragraph += "</a>"
                        }

                        .run = item.run
                    }
                    else if token.isElement("frame")
                    {
                        .finishFrame()
                    }
                    else if token.isElement("table-cell") and not .cells.isEmpty()
                    {
                        .finishParagraph()
                        .document.html += "</td>"
                        try .repeatContent(.cells.popBack())
                    }
                    else if token.isElement("table-row") and not .rows.isEmpty()
                    {
                        .finishParagraph()
                        .document.html += "</tr>"
                        discard .rowStyles.popBack()
                        try .repeatContent(.rows.popBack())
                    }
                    else if token.isElement("table")
                    {
                        .finishParagraph()
                        .document.html += "</table>"
                    }
                    else if token.isElement("list-item")
                    {
                        .finishParagraph()
                        .document.html += "</li>"
                    }
                    else if token.isElement("list") and not .lists.isEmpty()
                    {
                        .finishParagraph()
                        .document.html += .lists.popBack() ? "</ol>" : "</ul>"
                        discard .listNames.popBack()
                    }
                }

                if .titleDepth == depth
                {
                    .titleDepth = Swag.U64.Max
                }

                if body == depth
                {
                    body = Swag.U64.Max
                }

                depth -= 1
            }

            try .checkSize()
            if .textPreview and .document.paragraphs >= RichThumbnailParagraphLimit and .tag.isEmpty()
            {
                return #move .document
            }
        }

        .finishParagraph()
        if scan.damaged or
           not sawBody or
           not .inlines.isEmpty() or
           not .frames.isEmpty() or
           not .rows.isEmpty() or
           not .cells.isEmpty() or
           not .lists.isEmpty()
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if .textPreview
        {
            return #move .document
        }

        .document.readingWidth = .styles.page.pageWidthCssPixels()
        .document.simplified   = .document.simplified or .styles.page.limited
        .document.html         = .paperHtml(.document.html)
        return #move .document
    }

    mtd const paperHtml(source: string)->String
    {
        let background   = .styles.pageColor.isEmpty() ? String.from("FFFFFF") : .styles.pageColor
        let insets       = .styles.page.cssInsets()
        var html: String = "<html><head><style>p,h1,h2,h3,h4,h5,h6{margin:0;font-size:inherit;font-weight:normal}table{border-collapse:collapse}td{vertical-align:top}</style></head><body style=\"padding:"
        html += insets.toString()
        html += ";box-sizing:border-box;"
        let rgb  = catch StrConv.toU32(Format.toString("0x%", background)) orelse 0xFFFFFF_u32
        let luma = ((rgb >> 16) & 255) * 299 + ((rgb >> 8) & 255) * 587 + (rgb & 255) * 114
        html += Format.toString("background-color:#%;color:#%\">", background, luma < 128000 ? "FFFFFF" : "202024")
        html += source
        html += "</body></html>"
        return html
    }
}
