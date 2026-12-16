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
    anchor:      String
    page:        u32                // The authored page of a page-anchored frame, or 0.
    style:       Odf.Properties     // What the frame's graphic style says of its box.
    x:           f64                // The authored offset from its anchor.
    y:           f64                // The authored vertical offset from its anchor.
    measure:     f64                // The authored width, in points.
    extent:      f64                // The authored height, in points.
    placed:      bool               // The frame has an authored `svg:x`.
    placedUp:    bool               // The frame has an authored `svg:y`.
    text:        String             // The projection of its text box.
    boxOpen:     bool
}

private struct ColumnHint
{
    css:   String
    share: f64
    count: u32     // The column definition repeats this many times.
}

// The columns of one open table wait here for the first row, so that relative shares can be
// resolved against all of them.
private struct TableColumns
{
    hints:   Array!{ColumnHint}
    columns: u32
    flushed: bool
}

// A frame waiting for the page and column its anchor names.
private struct PageFrame
{
    page:   u32
    column: u32
    html:   String
}

// The paragraph state an open text box pauses while its own paragraphs are projected.
private struct PausedParagraph
{
    html:      String
    paragraph: String
    tag:       String
    runText:   String
    run:       Docx.RunFormat
    inlines:   Array!{Inline}
    floats:    String
    start:     u64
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
    rowStyles:    Array!{String}     // The style each open row passes to its cells.
    tables:       Array!{TableColumns}
    paused:       Array!{PausedParagraph}
    pageFrames:   Array!{PageFrame}
    floats:       String     // Frames the open paragraph lets text flow around.
    paragraphAt:  u64        // Where the open paragraph starts in the projection.
    heldBytes:    u64
    pageNumber:   u32    = 1
    pageColumn:   u32
    masterName:   String
    layout:       Odf.PageGeometry   // The page layout the text is on: columns, gap and text height.
    columnsOpen:  bool       // The projection is inside the column row of `columnPage`.
    columnPage:   u32
    columnIndex:  u32
    overflowed:   bool       // The open column began where the estimate says the text overflowed.
    fill:         f64        // The estimated height of the column text so far, in points.
    lineHeight:   f64        // What the open paragraph measures with.
    indent:       f64
    spaceBefore:  f64
    spaceAfter:   f64
    textChars:    u64
    frameBelow:   f64        // The bottom of the widest frames the paragraph anchors.
    frameBeside:  f64        // The bottom of the frames that text flows beside.
    lists:        Array!{bool}
    listNames:    Array!{String}
    titleDepth:   u64    = Swag.U64.Max
    encodedBytes: u64
    formulaParts: u64
    textPreview:  bool
}

private const PreviewStyleLimit = 512_u64
private const LineFactor        = 1.15_f64     // A line is this many times its font size tall.
private const GlyphFactor       = 0.46_f64     // An average glyph is this many times its font size wide.
private const MinimumFlowWidth  = 36.0_f64     // Points. Narrower than this, no text flows beside a frame.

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

// The height a picture takes at `measure` points of width, from the size its markup records.
private func scaledHeight(html: string, measure: f64)->f64
{
    var sizes: [2] f64
    var index = 0_u32
    for name in [" width=\"", " height=\""]
    {
        let at = Utf8.indexOf(html, name)
        if at == Swag.U64.Max
        {
            return 0
        }

        let start = at + name.count
        var end   = start
        while end < html.count and html[end] >= '0'_u8 and html[end] <= '9'_u8
        {
            end += 1
        }

        sizes[index] = catch StrConv.toF64(html[start until end]) orelse 0
        index += 1
    }

    return sizes[0] > 0 ? measure * sizes[1] / sizes[0] : 0
}

private impl Reader
{
    mtd checkSize() fail
    {
        let htmlLimit = .textPreview ? RichThumbnailHtmlLimit : 32 * 1024 * 1024_u64
        let held      = .heldBytes + .floats.count + .document.html.count + .paragraph.count + .runText.count + .specialText.count
        if held > htmlLimit or .document.paragraphs > 100_000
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

        .tag = "p"
        .releasePageFrames(ref .document.html)
        .paragraphAt         = .document.html.count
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
        .textChars += .runText.count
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
        .document.html += .paragraph.isEmpty() ? "<br>" : .paragraph.toString()
        .document.html += Format.toString("</%>", .tag)
        if not .floats.isEmpty()
        {
            .document.html.insert(.paragraphAt, .floats.toString())
            .floats.clear()
        }

        .document.paragraphs += 1
        .paragraph.clear()
        .tag.clear()
        .inlines.clear()
        .measureParagraph()
    }

    // The columns of a page fill by estimated height: Writer does not save where text overflows
    // from one column into the next, so the projection measures the text it has laid out.
    // Glyph and line factors track the serif and sans faces of the mementos. A frame beside the text lengthens the paragraph.
    mtd const measuring()->bool
    {
        return .layout.columns > 1 and
               .layout.columnHeight() > 0 and
               .paused.isEmpty() and
               .rows.isEmpty() and
               .tables.isEmpty()
    }

    mtd beginMeasure(properties: *const Odf.Properties)
    {
        if not .measuring()
        {
            return
        }

        let size   = cast(f64, .run.size ? .run.size : 24) * 0.5
        let format = properties.paragraph
        .lineHeight  = size * LineFactor
        .indent      = (format.indentMask & 1 ? cast(f64, format.left) / 20 : 0) +
                       (format.indentMask & 2 ? cast(f64, format.right) / 20 : 0)
        .spaceBefore = format.before > 0 ? cast(f64, format.before) / 20 : 0
        .spaceAfter  = format.after > 0 ? cast(f64, format.after) / 20 : 0
        .textChars   = 0
        .frameBelow  = 0
        .frameBeside = 0
    }

    mtd measureParagraph()
    {
        if not .measuring() or .lineHeight <= 0
        {
            return
        }

        let page    = .layout
        let width   = page.columnWidth(Math.min(.pageColumn, page.columns - 1)) - .indent
        let perLine = Math.max(width / (.lineHeight / LineFactor * GlyphFactor), 1)
        let lines   = Math.max(Math.ceil(cast(f64, .textChars) / perLine), 1)
        let text    = lines * .lineHeight
        var height  = Math.max(text, .frameBeside)
        if .frameBelow > 0
        {
            height = .frameBelow + (.textChars ? text : 0)
        }

        .fill       += .spaceBefore + height + .spaceAfter
        .lineHeight = 0
    }

    // A paragraph that does not leave room for one more line starts the next column, unless the
    // column is the last of the page, which the saved soft page break closes.
    mtd overflowColumn()
    {
        let page = .layout
        let room = page.columnHeight()
        if not .measuring() or
           not .lists.isEmpty() or
           .pageColumn + 1 >= page.columns or
           .fill + .lineHeight <= room
        {
            return
        }

        .pageColumn          += 1
        .fill                = 0
        .overflowed          = true
        .document.simplified = true
    }

    mtd startParagraph(token: *const Package.Token)
    {
        .finishParagraph()
        let properties = .styles.lookup(token.attribute("style-name") orelse "", .Paragraph)
        .document.simplified = .document.simplified or properties.limited
        .run      = {}
        .run.size = 24
        properties.applyRun(ref .run)
        .beginMeasure(ref properties)
        .overflowColumn()
        var level = properties.paragraph.heading()
        if token.isElement("h")
        {
            level = catch StrConv.toU32(token.attribute("outline-level") orelse "1") orelse 1
            level = Math.clamp(level, 1, 6)
        }

        .tag = level ? Format.toString("h%", level) : String.from("p")
        let master = properties.masterPage.count and (not .document.paragraphs or properties.masterPage != .masterName)
        if master
        {
            // A paragraph that names a master page starts a page with that master's layout.
            if .document.paragraphs
            {
                .closeColumns()
                .document.html += "<hr>"
                .advancePage()
            }

            let found = .styles.layoutOf(properties.masterPage)
            if found.found
            {
                .layout = found.page
            }
            else
            {
                .document.simplified = true
            }

            .masterName = properties.masterPage
        }
        else if properties.paragraph.pageBefore == .On and .document.paragraphs
        {
            if .layout.columns <= 1
            {
                .document.html += "<hr>"
            }

            .advancePage()
        }
        else if properties.columnBreak and .document.paragraphs
        {
            .advanceColumn()
        }

        .syncColumns()
        .releasePageFrames(ref .document.html)
        .paragraphAt = .document.html.count

        // A highlight set on the paragraph's text paints behind the text, which every run carries,
        // and not behind the empty line or the whole block.
        var block = .run
        block.highlight.clear()
        var css = properties.paragraph.css()
        css += block.css()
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

    // Each column joins the open table's hints, in authored order. The first row lays them out.
    mtd readColumn(token: *const Package.Token)
    {
        if .tables.isEmpty()
        {
            return
        }

        let properties = .styles.lookup(token.attribute("style-name") orelse "", .Column)
        var count      = catch StrConv.toU32(token.attribute("number-columns-repeated") orelse "1") orelse 1
        let table      = .tables.backPtr()
        if count > 256 or table.columns + count > 1024
        {
            count                = Math.min(count, Math.max(1024 - Math.min(table.columns, 1024), 1))
            count                = Math.min(count, 256)
            .document.simplified = true
        }

        .document.simplified = .document.simplified or properties.limited
        table.columns        += count
        table.hints.add({properties.cellCss, properties.relWidth, count})
    }

    // Writer lays the columns out by their relative shares when every column has one, and by
    // their saved widths otherwise.
    mtd flushColumns()
    {
        if .tables.isEmpty() or .tables.back().flushed
        {
            return
        }

        let numbers: Globalization.NumberFormatInfo
        let table = .tables.backPtr()
        table.flushed = true
        var total  = 0.0_f64
        var shared = not table.hints.isEmpty()
        for hint in table.hints
        {
            total  += hint.share * cast(f64, hint.count)
            shared = shared and hint.share > 0
        }

        for hint in table.hints
        {
            .document.html += "<colgroup>"
            for hint.count
            {
                .document.html += "<col style=\""
                if shared
                {
                    .document.html += Format.toString("width:%", numbers.format(hint.share * 100 / total, 3))
                    .document.html += "%;"
                }
                else
                {
                    Package.appendHtmlEscaped(ref .document.html, hint.css.toString())
                }

                .document.html += "\">"
            }

            .document.html += "</colgroup>"
        }
    }

    mtd advancePage()
    {
        .pageNumber += 1
        .pageColumn = 0
        .fill       = 0
        .overflowed = false
    }

    // Opens the box of one text column. The row lays the boxes out side by side, each with the
    // share of the text area and the inner space that the page layout gives it.
    mtd openColumn(index: u32)
    {
        let numbers: Globalization.NumberFormatInfo
        let page  = .layout
        let share = page.columnBox(index) * 100 / page.textWidth()
        .document.html += "<div style=\"box-sizing:border-box;flex:none;width:"
        .document.html += numbers.format(share, 3)
        .document.html += "%;padding:0 "
        .document.html += numbers.format(page.columnEnd(index), 3)
        .document.html += "pt 0 "
        .document.html += numbers.format(page.columnStart(index), 3)
        .document.html += "pt;\">"
    }

    // Brings the projection into the column box where the text has arrived. A page of several
    // columns is a row of boxes, and the next page starts a new row below a rule. The
    // projection waits for a place between blocks, so that no list, table or box is cut.
    mtd syncColumns()
    {
        let page = .layout
        if page.columns <= 1 and .columnsOpen and .rows.isEmpty() and .tables.isEmpty()
        {
            .closeColumns()
        }

        if page.columns <= 1 or
           not .rows.isEmpty() or
           not .paused.isEmpty() or
           not .lists.isEmpty() or
           not .tables.isEmpty()
        {
            return
        }

        if .columnsOpen and .columnPage == .pageNumber and .columnIndex == .pageColumn
        {
            return
        }

        var next = 0_u32
        if .columnsOpen
        {
            .document.html += "</div>"
            if .columnPage == .pageNumber
            {
                next = .columnIndex + 1
            }
            else
            {
                .document.html += "</div><hr>"
                .columnsOpen = false
            }
        }

        if not .columnsOpen
        {
            .document.html += "<div style=\"display:flex;align-items:flex-start;\">"
            .columnsOpen = true
        }

        while next <= .pageColumn
        {
            .openColumn(next)
            if next < .pageColumn
            {
                .document.html += "</div>"
            }

            next += 1
        }

        .columnPage  = .pageNumber
        .columnIndex = .pageColumn
    }

    mtd closeColumns()
    {
        if .columnsOpen
        {
            .document.html += "</div></div>"
            .columnsOpen = false
        }
    }

    // A column break in the last column continues on the next page.
    mtd advanceColumn()
    {
        let page = .layout
        if .overflowed and page.columnHeight() > 0 and .fill < page.columnHeight() * 0.25
        {
            // The estimate had already opened this column, a little early: the break is the same one.
            .overflowed = false
            .fill       = 0
            return
        }

        .overflowed = false
        .fill       = 0
        .pageColumn += 1
        if .pageColumn >= .layout.columns
        {
            .advancePage()
        }
    }

    // Appends the frames whose page and column the text has reached to `target`.
    mtd releasePageFrames(target: *String)
    {
        if .pageFrames.isEmpty() or not .rows.isEmpty() or not .paused.isEmpty()
        {
            return
        }

        var waiting: Array!{PageFrame}
        for frame in .pageFrames
        {
            if frame.page < .pageNumber or (frame.page == .pageNumber and frame.column <= .pageColumn)
            {
                target.append(frame.html.toString())
            }
            else
            {
                waiting.add(frame)
            }
        }

        .pageFrames = #move waiting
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

    // A text box pauses the anchor paragraph and projects its own paragraphs on their own.
    mtd openBox()
    {
        var paused: PausedParagraph
        paused.html      = #move .document.html
        paused.paragraph = #move .paragraph
        paused.tag       = #move .tag
        paused.runText   = #move .runText
        paused.run       = .run
        paused.inlines   = #move .inlines
        paused.floats    = #move .floats
        paused.start     = .paragraphAt
        .heldBytes       += paused.html.count + paused.paragraph.count
        .paused.add(#move paused)
        .document.html.clear()
        .paragraph.clear()
        .tag.clear()
        .runText.clear()
        .inlines.clear()
        .floats.clear()
        .frames.backPtr().boxOpen = true
    }

    mtd closeBox()
    {
        .finishParagraph()
        var paused = .paused.popBack()
        let frame  = .frames.backPtr()
        frame.text     = #move .document.html
        frame.boxOpen  = false
        .heldBytes     -= Math.min(.heldBytes, paused.html.count + paused.paragraph.count)
        .document.html = #move paused.html
        .paragraph     = #move paused.paragraph
        .tag           = #move paused.tag
        .runText       = #move paused.runText
        .run           = paused.run
        .inlines       = #move paused.inlines
        .floats        = #move paused.floats
        .paragraphAt   = paused.start
    }

    // The side a frame floats to, or empty when its text does not flow beside it. `offset` is
    // the frame's distance from the left of the `area` it sits in.
    mtd const floatSide(frame: *const Frame, offset, area: f64)->string
    {
        let wrap = frame.style.wrap
        if wrap != "parallel" and
           wrap != "dynamic" and
           wrap != "biggest" and
           wrap != "left" and
           wrap != "right"
        {
            return ""
        }

        // The text flows on the side of the wrap, so the frame takes the opposite one.
        if wrap == "left"
        {
            return "right"
        }

        if wrap == "right"
        {
            return "left"
        }

        if frame.style.placement == "right"
        {
            return "right"
        }

        if frame.style.placement == "left"
        {
            return "left"
        }

        if frame.style.placement == "center"
        {
            return ""
        }

        // A frame that leaves no room for a word beside it keeps its text below.
        if area - frame.measure - Math.max(offset, 0) < MinimumFlowWidth
        {
            return ""
        }

        return offset + frame.measure * 0.5 > area * 0.5 ? "right" : "left"
    }

    // The column of a page whose text area holds the horizontal offset.
    mtd const columnAt(offset: f64)->u32
    {
        let page = .layout
        var edge = 0.0_f64
        for column in page.columns - 1
        {
            edge += page.columnBox(column)
            if offset < edge
            {
                return column
            }
        }

        return page.columns - 1
    }

    // A run-through frame of a paragraph covers its text at the authored offsets from the
    // paragraph. The other anchors keep their flow, which has no page to measure against.
    mtd const runsThrough(frame: *const Frame)->bool
    {
        if frame.style.wrap != "run-through" or frame.anchor != "paragraph" or frame.measure <= 0
        {
            return false
        }

        let across = frame.style.placement.isEmpty() or frame.style.placement == "from-left"
        return across and frame.placed and .fromParagraphTop(frame)
    }

    // The frame's vertical offset, when there is none, or when it measures from its paragraph.
    mtd const fromParagraphTop(frame: *const Frame)->bool
    {
        return not frame.placedUp or
               frame.style.placeUp == "from-top" and
               (frame.style.placeUpFrom.isEmpty() or
                frame.style.placeUpFrom == "paragraph" or
                frame.style.placeUpFrom == "paragraph-content")
    }

    // Projects an anchored frame as a block that text flows around, or as a block of its own.
    // A page-anchored frame waits for the paragraph that starts its page and column.
    mtd placeFrame(frame: *const Frame, content: string)
    {
        let numbers: Globalization.NumberFormatInfo
        let page      = .layout
        let textWidth = page.valid ? page.width - page.left - page.right : 480
        let onPage    = frame.anchor == "page"
        var offset    = frame.placed ? frame.x : 0
        if frame.style.placeFrom == "page" or (onPage and frame.style.placeFrom.isEmpty())
        {
            offset -= page.valid ? page.left : 0
        }

        let column = onPage ? .columnAt(offset) : 0
        let shown  = onPage ? column : Math.min(.pageColumn, page.columns - 1)
        let area   = page.valid ? page.columnWidth(shown) : textWidth
        if onPage or frame.style.placeFrom == "page"
        {
            offset -= page.columnText(shown)
        }

        let over = .runsThrough(frame)
        if not over and not onPage and .measuring()
        {
            let bottom = (frame.placedUp ? frame.y : 0) + frame.extent
            if frame.measure >= area * 0.6
            {
                .frameBelow = Math.max(.frameBelow, bottom)
            }
            else
            {
                .frameBeside = Math.max(.frameBeside, bottom)
            }
        }

        var css: String = "box-sizing:border-box;max-width:100%;"
        css += frame.style.cellCss
        if frame.measure > 0
        {
            css += Format.toString("width:%pt;", numbers.format(frame.measure, 3))
        }

        if frame.extent > 0 and not frame.text.isEmpty()
        {
            css += Format.toString("min-height:%pt;", numbers.format(frame.extent, 3))
        }

        let side = over ? "" : .floatSide(frame, offset, area)
        if over
        {
            // The frame ignores the text and covers it, at the offsets its file records.
            css += Format.toString("position:absolute;left:%pt;top:%pt;",
                                   numbers.format(offset, 3),
                                   numbers.format(frame.placedUp ? frame.y : 0, 3))
        }
        else if side.count
        {
            css += Format.toString("float:%;", side)
        }
        else if frame.style.placement == "center"
        {
            css += "margin-left:auto;margin-right:auto;"
        }
        else if frame.style.placement == "right"
        {
            css += "margin-left:auto;"
        }
        else if offset > 0
        {
            css += Format.toString("margin-left:%pt;", numbers.format(Math.min(offset, area), 3))
        }

        if not over and not side.count and frame.anchor == "paragraph" and frame.placedUp and frame.y > 0 and .fromParagraphTop(frame)
        {
            // A block frame starts below the offset its file records and pushes the text down.
            css += Format.toString("margin-top:%pt;", numbers.format(frame.y, 3))
        }

        var box: String = "<div style=\""
        Package.appendHtmlEscaped(ref box, css.toString())
        box += "\">"
        box += content
        box += "</div>"
        if over
        {
            box = Format.toString("<div style=\"position:relative;z-index:1;height:0;\">%</div>", box)
        }

        .document.simplified = .document.simplified or (frame.style.wrap == "run-through" and not over) or frame.style.limited
        if onPage and .pageFrames.count < 512
        {
            .pageFrames.add({frame.page ? frame.page : .pageNumber, column, box})
        }
        else if .tag.isEmpty()
        {
            .document.html += box
        }
        else if over
        {
            // The covering frames come first, so that the offsets measure from the paragraph's top.
            .floats.insert(0, box.toString())
        }
        else
        {
            .floats += box
        }
    }

    mtd finishFrame()
    {
        if .frames.isEmpty()
        {
            return
        }

        var frame       = .frames.popBack()
        let floating    = frame.anchor != "as-char"
        let description = frame.description.isEmpty() ? String.from(texts().ui_ImageDescription) : frame.description
        if floating and not frame.text.isEmpty()
        {
            .placeFrame(ref frame, frame.text.toString())
            return
        }

        for path in frame.paths
        {
            let html = .image(path.toString(), frame.width, frame.height, description)
            if html.isEmpty()
            {
                continue
            }

            if frame.extent <= 0 and frame.measure > 0
            {
                frame.extent = scaledHeight(html.toString(), frame.measure)
            }

            if floating
            {
                .placeFrame(ref frame, html.toString())
            }
            else
            {
                .appendTrusted(html)
                .frameBeside = Math.max(.frameBeside, frame.extent)
            }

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
        .layout        = .styles.page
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
                        frame.anchor = token.attribute("anchor-type") orelse "as-char"
                        frame.style  = .styles.lookup(token.attribute("style-name") orelse "", .Graphic)
                        frame.page   = catch StrConv.toU32(token.attribute("anchor-page-number") orelse "0") orelse 0
                        let width  = Odf.points(token.attribute("width") orelse "")
                        let height = Odf.points(token.attribute("height") orelse token.attribute("min-height") orelse "")
                        let offset = Odf.points(token.attribute("x") orelse "")
                        let raise  = Odf.points(token.attribute("y") orelse "")
                        if width.valid and height.valid and width.value > 0 and height.value > 0
                        {
                            frame.width  = cast(u32, Math.round(width.value * 4 / 3))
                            frame.height = cast(u32, Math.round(height.value * 4 / 3))
                        }

                        frame.measure = width.valid ? width.value : 0
                        frame.extent  = height.valid ? height.value : 0
                        frame.x       = offset.valid ? offset.value : 0
                        frame.placed  = offset.valid
                        frame.y       = raise.valid ? raise.value : 0
                        frame.placedUp = raise.valid
                        .frames.add(#move frame)
                    }
                    else if token.isElement("text-box") and
                            not .frames.isEmpty() and
                            .frames.back().anchor != "as-char"
                    {
                        .openBox()
                    }
                    else if token.isElement("soft-page-break") and .paused.isEmpty()
                    {
                        .advancePage()
                        if .tag.isEmpty()
                        {
                            .syncColumns()
                            .releasePageFrames(ref .document.html)
                        }
                        else if .paragraph.isEmpty() and .runText.isEmpty()
                        {
                            // The break opens the paragraph, so all of it belongs to the new page.
                            .syncColumns()
                            .releasePageFrames(ref .document.html)
                            .paragraphAt = .document.html.count
                        }
                        else
                        {
                            .releasePageFrames(ref .floats)
                        }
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
                        .syncColumns()
                        let properties = .styles.lookup(token.attribute("style-name") orelse "", .Table)
                        .document.html += "<table style=\""
                        Package.appendHtmlEscaped(ref .document.html, properties.cellCss)
                        .document.html += "\">"
                        .tables.add({})
                        .document.tables     += 1
                        .document.simplified = .document.simplified or properties.limited
                    }
                    else if token.isElement("table-column")
                    {
                        .readColumn(ref token)
                    }
                    else if token.isElement("table-header-rows")
                    {
                        .flushColumns()
                        .document.html += "<thead>"
                    }
                    else if token.isElement("table-row")
                    {
                        .finishParagraph()
                        .flushColumns()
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
                    else if token.isElement("text-box") and not .frames.isEmpty() and .frames.back().boxOpen
                    {
                        .closeBox()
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
                    else if token.isElement("table-header-rows")
                    {
                        .document.html += "</thead>"
                    }
                    else if token.isElement("table") and not .tables.isEmpty()
                    {
                        .finishParagraph()
                        .flushColumns()
                        discard .tables.popBack()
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
            if .textPreview and
               .document.paragraphs >= RichThumbnailParagraphLimit and
               .tag.isEmpty() and
               .paused.isEmpty()
            {
                .closeColumns()
                return #move .document
            }
        }

        .finishParagraph()
        .closeColumns()
        if not .pageFrames.isEmpty()
        {
            // A frame whose page the projection never reaches keeps its content, after the text.
            .document.simplified = true
            for frame in .pageFrames
            {
                .document.html += frame.html
            }

            .pageFrames.clear()
        }

        if scan.damaged or
           not sawBody or
           not .paused.isEmpty() or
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
