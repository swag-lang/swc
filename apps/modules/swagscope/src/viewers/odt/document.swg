#global internal
#global namespace Viewers.Odt

using Core, Pixel

// A self-contained reading projection of an OpenDocument text package.
struct Document
{
    html:          String
    readingWidth:  f32  = 680
    readingHeight: f32  = 850
    paragraphs:    u64
    tables:        u64
    images:        u64
    omitted:       u64
    simplified:    bool
    properties:    Package.DocumentProperties     // What the package says of the document.
    acceptedHtml:  String                         // The projection with every change accepted; empty when the document has none.
    changes:       Array!{Docx.Change}            // The tracked changes, in the order of the text.
    showingMarkup: bool = true                    // Whether the page draws the tracked changes; it reads the accepted text otherwise.
    currentChange: u64                            // The change the reader last moved to, counted from 1, or 0 for none.
}

private struct Inline
{
    name: String
    look: u32     // The look of the text around the element, in `RunLooks`.
    link: bool
}

// A run format with the markup that it stands for.
private struct RunLook
{
    run:     Docx.RunFormat
    opening: String
    closing: String
    hidden:  bool
}

// The formats of the runs of a document. Runs repeat a few of them, so each is derived and written once.
private struct RunLooks
{
    items:   Array!{RunLook}
    derived: HashTable!{u64, u32}     // The look that a style gives over another one, by both identities.
}

private const ParagraphTags = ["p", "h1", "h2", "h3", "h4", "h5", "h6"]     // By outline level.
private const PlainLook     = 0_u32     // The text that no style touches.
private const RunLooksLimit = 4096_u64

private impl RunLooks
{
    mtd reset()
    {
        .items.clear()
        .derived.clear()
        var plain: Docx.RunFormat
        plain.size = 24
        discard .add(plain)
    }

    mtd add(run: Docx.RunFormat)->u32
    {
        // The markup of a mark that no text contains tells what stands before the text and after it.
        const Mark = "\x01"
        var look = RunLook{run: run}
        var markup: String
        run.appendHtml(ref markup, Mark)
        let at = Utf8.indexOf(markup, Mark)
        look.hidden = at == Swag.U64.Max
        if not look.hidden
        {
            look.opening = markup.toString()[until at]
            look.closing = markup.toString()[at + 1 to]
        }

        .items.add(#move look)
        return cast(u32, .items.count - 1)
    }

    // The look of text in the style `properties` inside text of the look `base`.
    mtd derive(base: u32, properties: *const Odf.Properties)->u32
    {
        let key = Math.make64(base, properties.id)
        if let known = .derived.tryFind(key)
        {
            return known.value
        }

        var run = .items[base].run
        properties.applyRun(ref run)
        let result = .add(run)
        .derived.add(key, result)
        return result
    }
}

// Whether the text has a character that a run writes in its complex-script format. `RunLook` holds the other format.
private func mayHoldComplexScript(source: string)->bool
{
    // The lead bytes of the blocks that `Docx.isComplexScript` names, and of a few neighbors.
    for byte in cast([..] const u8, source) where byte >= 0xD6 and (byte <= 0xE0 or byte == 0xEF)
    {
        return true
    }

    return false
}

// What the opening tag of a paragraph says of its style.
private struct ParagraphLook
{
    css:  String     // Escaped for an attribute.
    look: u32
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

// One paragraph or table of a balanced text section, with the height it takes in a column.
private struct SectionBlock
{
    start:  u64
    height: f64
    forced: bool     // An authored column break opens the column this block starts.
}

// A text section with columns. Writer balances its text over them, so the projection waits for the end
// of the section to place whole blocks where the columns are even.
private struct SectionFlow
{
    active: bool
    depth:  u64
    start:  u64
    forced: bool
    outer:  Odf.PageGeometry
    blocks: Array!{SectionBlock}
}

impl SectionFlow
{
    // Whether the blocks, kept in order, fit `columns` columns no taller than `limit`.
    mtd const fits(limit: f64, columns: u32)->bool
    {
        var column = 1_u32
        var used   = 0.0_f64
        for block in .blocks
        {
            if used > 0 and used + block.height > limit + 0.001
            {
                column += 1
                used   = 0
            }

            used += block.height
        }

        return column <= columns
    }

    // The column of each block: the authored breaks when there are any, else the least height that holds
    // the blocks in `columns` columns, filled from the first.
    mtd const assign(columns: u32)->Array!{u32}
    {
        var result: Array!{u32}
        var forced = false
        for block in .blocks
        {
            forced = forced or block.forced
        }

        var column = 0_u32
        if forced
        {
            for block in .blocks
            {
                if block.forced and result.count
                {
                    column = Math.min(column + 1, columns - 1)
                }

                result.add(column)
            }

            return result
        }

        var tallest = 0.0_f64
        var total   = 0.0_f64
        for block in .blocks
        {
            tallest = Math.max(tallest, block.height)
            total   += block.height
        }

        var low  = tallest
        var high = total
        for _ in 48
        {
            let middle = (low + high) * 0.5
            if .fits(middle, columns)
            {
                high = middle
            }
            else
            {
                low = middle
            }
        }

        var used = 0.0_f64
        for block in .blocks
        {
            if used > 0 and used + block.height > high + 0.001 and column + 1 < columns
            {
                column += 1
                used   = 0
            }

            result.add(column)
            used += block.height
        }

        return result
    }
}

// Where the lines of a paragraph break when `perLine` characters fit on a line: the byte offset of the
// first byte of each line after the first. A `<br>` ends a line.
private struct Wrapped
{
    lines:  u64 = 1
    breaks: Array!{u64}
}

private struct Wrapper
{
    perLine: f64
    column:  f64
    word:    f64
    start:   u64
    result:  Wrapped
}

private impl Wrapper
{
    // Puts the pending word on the open line, or on a new one when it does not fit.
    mtd place()
    {
        if .word > 0
        {
            if .column > 0 and .column + 1 + .word > .perLine
            {
                .result.lines += 1
                .result.breaks.add(.start)
                .column = .word
            }
            else
            {
                .column += (.column > 0 ? 1.0_f64 : 0.0_f64) + .word
            }
        }

        .word = 0
    }
}

private func wrapText(html: string, perLine: f64)->Wrapped
{
    var wrapper: Wrapper
    wrapper.perLine = perLine
    var at = 0_u64
    while at < html.count
    {
        let byte = html[at]
        if byte == '<'_u8
        {
            var end = at
            while end < html.count and html[end] != '>'_u8
            {
                end += 1
            }

            let lineBreak = at + 2 < html.count and html[at + 1] == 'b'_u8 and html[at + 2] == 'r'_u8
            at = end + 1
            if lineBreak
            {
                wrapper.place()
                wrapper.result.lines += 1
                wrapper.result.breaks.add(at)
                wrapper.column = 0
                wrapper.start  = at
            }

            continue
        }

        if byte == ' '_u8
        {
            wrapper.place()
            at += 1
            wrapper.start = at
            continue
        }

        // An entity is one character, and only the first byte of a UTF-8 sequence counts.
        if byte == '&'_u8
        {
            while at < html.count and html[at] != ';'_u8
            {
                at += 1
            }

            wrapper.word += 1
        }
        else if (byte & 0xC0) != 0x80
        {
            wrapper.word += 1
        }

        at += 1
    }

    wrapper.place()
    return wrapper.result
}

// The tags that are open at `offset` of the paragraph markup: `closing` ends them and `reopening` starts them again.
private func openTags(html: string, offset: u64)->struct { closing: String, reopening: String }
{
    var result: #returntype
    var open:   Array!{String}
    var names:  Array!{String}
    var at = 0_u64
    while at < offset and at < html.count
    {
        if html[at] != '<'_u8
        {
            at += 1
            continue
        }

        var end = at
        while end < html.count and html[end] != '>'_u8
        {
            end += 1
        }

        let ending = at + 1 < html.count and html[at + 1] == '/'_u8
        var first  = at + (ending ? 2 : 1)
        var last   = first
        while last < end and html[last] != ' '_u8 and html[last] != '/'_u8
        {
            last += 1
        }

        let name  = html[first until last]
        let empty = name == "br" or
                    name == "img" or
                    name == "hr" or
                    name == "col" or
                    (end > at and html[end - 1] == '/'_u8)
        if not empty
        {
            if ending
            {
                if not open.isEmpty()
                {
                    discard open.popBack()
                    discard names.popBack()
                }
            }
            else
            {
                open.add(String.from(html[at to end]))
                names.add(String.from(name))
            }
        }

        at = end + 1
    }

    for tag in open
    {
        result.reopening += deref tag
    }

    var index = names.count
    while index > 0
    {
        index -= 1
        result.closing += "</"
        result.closing += names[index]
        result.closing += ">"
    }

    return result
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
    look:      u32
    inlines:   Array!{Inline}
    floats:    String
    start:     u64
    below:     String
    lateAt:    f64
    lists:     Array!{OpenList}
    measures:  [7] f64     // The line height, indent, spacings, characters and frame bottoms of the paused paragraph.
}

// The deleted text being read in place of its `text:change` mark. Its first paragraph continues the open one, and
// the text after the mark continues its last.
private struct DeletedText
{
    active:     bool
    inline:     bool
    depth:      u64     // The depth of the mark.
    paragraphs: u64
}

// What stands before the text of a paragraph: the mark or number of its item or heading.
private struct Label
{
    text:     String
    room:     f64     // Points of the first line that the label takes at least.
    followed: String
    run:      Docx.RunFormat
    picture:  String     // The picture of the label in the package, and its size in points.
    across:   f64
    tall:     f64
    placed:   bool     // The label gives the paragraph its left margin and first line, in twips.
    left:     s32
    first:    s32
}

// One open `text:list` and the item that is open in it.
private struct OpenList
{
    style:    u64     // The position of its style in the catalog, or `Swag.U64.Max`.
    name:     String
    run:      u64      // The numbers it counts with, which later lists can continue.
    pending:  bool     // The item has not shown its label yet.
    value:    u32      // The number that the item sets, when `numbered`.
    numbered: bool
}

private struct Repeated
{
    paragraphs: u64
    images:     u64
    omitted:    u64
    count:      u32 = 1
}

private struct Reader
{
    fileName:     string = ""
    late archive: *const Archive.Zip
    late styles:  *const Odf.StyleCatalog
    document:     Document
    source:       string = ""     // The content part, which the deleted text is read again from.
    depth:        u64             // The nesting of the elements read so far, and of the open body and skipped element.
    bodyDepth:    u64    = Swag.U64.Max
    skipDepth:    u64    = Swag.U64.Max
    sawBody:      bool
    showMarkup:   bool   = true     // Draws the tracked changes; otherwise the text reads as if they were accepted.
    review:       ReviewIndex
    authors:      Array!{String}
    openChanges:  Array!{u64}     // The changes whose text is open, counted from 1, innermost last.
    deletion:     DeletedText
    openComments: Array!{String}     // The names of the commented ranges that are open.
    pendingMarks: String             // Anchors that wait for the next paragraph.
    asides:       Array!{Aside}      // The notes and comments being read, innermost last.
    footnotes:    Array!{Aside}
    endnotes:     Array!{Aside}
    comments:     Array!{Aside}
    paragraph:    String
    tag:          String
    runText:      String
    look:         u32     // The look of the open run.
    looks:        RunLooks
    styled:       HashTable!{u64, ParagraphLook}     // The looks of the paragraphs, by style and place.
    inlines:      Array!{Inline}
    frames:       Array!{Frame}
    cells:        Array!{Repeated}
    rows:         Array!{Repeated}
    tables:       Array!{Table}
    paused:       Array!{PausedParagraph}
    pageFrames:   Array!{PageFrame}
    floats:       String     // Frames the open paragraph lets text flow around.
    lateFloats:   String     // A frame that starts below the top of the paragraph, where the text before it runs full width.
    lateAt:       f64        // The distance of that frame from the top of the paragraph, in points.
    paragraphAt:  u64        // Where the open paragraph starts in the projection.
    heldBytes:    u64
    pageNumber:   u32    = 1
    pageColumn:   u32
    masterName:   String
    layout:       Odf.PageGeometry     // The page layout the text is on: columns, gap and text height.
    section:      SectionFlow
    cellWidth:    f64      // The estimated width of the text of the open table cell, in points.
    cellPadding:  f64      // The padding above and below it.
    cellHeight:   f64      // The estimated height of the text of the open cell so far.
    cellRows:     u32      // The rows the cell spans.
    columnsOpen:  bool     // The projection is inside the column row of `columnPage`.
    columnPage:   u32
    columnIndex:  u32
    overflowed:   bool     // The open column began where the estimate says the text overflowed.
    fill:         f64      // The estimated height of the column text so far, in points.
    lineHeight:   f64      // What the open paragraph measures with.
    indent:       f64
    spaceBefore:  f64
    spaceAfter:   f64
    textChars:    u64
    frameBelow:   f64     // The bottom of the widest frames the paragraph anchors.
    frameBeside:  f64     // The bottom of the frames that text flows beside.
    lists:        Array!{OpenList}
    listRuns:     Array!{Odf.ListNumbers}
    listIds:      HashTable!{String, u64}     // The numbers of the lists that others name to continue them.
    outline:      Odf.ListNumbers             // The numbers of the headings.
    titleDepth:   u64    = Swag.U64.Max
    encodedBytes: u64
    formulaParts: u64
    textPreview:  bool
    lines:        f64      // About how many lines the projection takes, for the length of an opening.
    unsettled:    bool     // The projection depends on text that an opening does not read.
}

// The tint of commented text, which leaves the text of a light page its own color.
private const CommentTint = "FFF2B8"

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
    if Swag.isCancelled() or (try File.info(fileName)).size > richThumbnailPackageLimit()
    {
        return {}
    }

    let archive = try openText(fileName)
    let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
    let content = try parts.text("content.xml", limit: richThumbnailXmlLimit())
    var styled  = catch readStyledPreview(content, ref parts) orelse {}
    if styled.layoutWidth > 0
    {
        return #move styled
    }

    var styles: Odf.StyleCatalog
    styles.finish()
    var reader   = Reader{archive: ref archive, source: content, styles: ref styles, textPreview: true}
    var document = try reader.read()
    return {html: #move document.html}
}

private func openText(fileName: string)->Archive.Zip fail
{
    return try Odf.openPackage(fileName, "application/vnd.oasis.opendocument.text", texts().err_Invalid, texts().err_TooLarge, texts().err_Encrypted)
}

private func readStyledPreview(content: string, parts: *const Package.PartReader)->Preview fail
{
    var styles: Odf.StyleCatalog
    try styles.read(try parts.text("styles.xml", required: false, limit: richThumbnailXmlLimit()))
    try styles.read(Odf.contentHead(content))
    if styles.styles.count > PreviewStyleLimit or Swag.isCancelled()
    {
        return {}
    }

    styles.finish()
    var reader   = Reader{archive: parts.archive, source: content, styles: ref styles, textPreview: true}
    var document = try reader.read()
    if document.html.isEmpty() or Swag.isCancelled()
    {
        return {}
    }

    reader.layOnPaper(ref document.html)
    if document.html.count > richThumbnailHtmlLimit()
    {
        return {}
    }

    return {html: #move document.html, layoutWidth: styles.page.pageWidthCssPixels()}
}

// How much of the content part an opening reads: enough for most texts, then enough for a text that starts after a very
// long list of automatic styles or of tracked changes. A part that the first size holds is as fast to read whole.
private const OpeningSources = [512 * 1024_u64, 4 * 1024 * 1024]
private const OpeningLines   = 160.0_f64     // About three pages of text, which cover the tallest windows.
private const LineCharacters = 80.0_f64      // What a line of a page is counted for.
private const LineExtent     = 14.0_f64      // The points of a picture that count as a line.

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

        if .changes.count
        {
            result += .changes.count == 1 ? String.from(Docx.texts().ui_OneChange) : Format.toString(Docx.texts().ui_Changes, .changes.count)
        }

        if .simplified
        {
            result += texts().ui_LayoutSimplified
        }

        return result
    }

    func load(fileName: string)->Document fail
    {
        let archive = try openText(fileName)
        let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
        let content = try parts.text("content.xml")
        let styles  = try readStyles(try parts.text("styles.xml", required: false, limit: StylesLimit), content)
        let review  = try ReviewIndex.parse(content)
        var reader  = Reader{fileName: fileName, archive: ref archive, source: content, styles: ref styles, review: review}
        var result  = try reader.read()
        if result.changes.count
        {
            var accepting = Reader{fileName: fileName, archive: ref archive, source: content, styles: ref styles, review: review, showMarkup: false}
            var accepted  = try accepting.read()
            swap(ref result.acceptedHtml, ref accepted.html)
        }

        result.properties = Package.DocumentProperties.read(fileName, ref archive)
        return result
    }

    // Projects the beginning of a long text from the beginning of its content part, for the reader to see while `load`
    // projects all of it. The text is made of whole blocks in the markup that `load` gives them.
    //
    // The document has no text when the content part is short, or when its beginning settles no block.
    func loadOpening(fileName: string)->Document fail => try loadOpeningWithin(fileName, OpeningSources)

    // Tries each of the `sources` in turn, which are sizes of the beginning to read, until one gives enough text.
    func loadOpeningWithin(fileName: string, sources: [..] const u64)->Document fail
    {
        let archive = try openText(fileName)
        let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}
        let entry   = parts.tryFindEntry("content.xml")
        if not entry or entry.uncompressedSize <= sources[0]
        {
            return {}
        }

        let common = try parts.text("styles.xml", required: false, limit: StylesLimit)
        var result: #returntype
        for limit in sources
        {
            let content = try parts.textStart("content.xml", limit)
            let styles  = try readStyles(common, content)
            let review  = try ReviewIndex.parse(content)
            var reader  = Reader{fileName: fileName, archive: ref archive, source: content, styles: ref styles, review: review}
            result = try reader.readOpening()
            if reader.lines >= OpeningLines or limit >= entry.uncompressedSize or Swag.isCancelled()
            {
                break
            }
        }

        return result
    }
}

private const StylesLimit = 8 * 1024 * 1024_u64

private func readStyles(common, content: string)->Odf.StyleCatalog fail
{
    var styles: #returntype
    try styles.read(common)
    try styles.read(Odf.contentHead(content))
    styles.finish()
    return styles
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
        index        += 1
    }

    return sizes[0] > 0 ? measure * sizes[1] / sizes[0] : 0
}

private impl Reader
{
    mtd const htmlLimit()->u64 => .textPreview ? richThumbnailHtmlLimit() : 32 * 1024 * 1024_u64

    mtd checkSize() fail
    {
        let held = .heldBytes + .floats.count + .document.html.count + .paragraph.count + .runText.count
        if held > .htmlLimit() or .document.paragraphs > 100_000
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
        .look                = PlainLook
        .document.simplified = true
    }

    // The size of the open run, in points.
    mtd const textSize()->f64
    {
        let size = .looks.items[.look].run.size
        return cast(f64, size ? size : 24) * 0.5
    }

    mtd flushRun()
    {
        if .runText.isEmpty()
        {
            return
        }

        .textChars += .runText.count
        if .marked() or mayHoldComplexScript(.runText)
        {
            var escaped: String
            Package.appendHtmlEscaped(ref escaped, .runText)
            .appendRun(escaped)
        }
        else if let look = ref .looks.items[.look] where not look.hidden
        {
            .paragraph += look.opening
            Package.appendHtmlEscaped(ref .paragraph, .runText)
            .paragraph += look.closing
        }

        .runText.clear()
    }

    // Whether review marks change the look of the text.
    mtd const marked()->bool => not .openComments.isEmpty() or (.showMarkup and not .openChanges.isEmpty())

    mtd appendTrusted(source: string)
    {
        .ensureParagraph()
        .flushRun()
        .appendRun(source)
    }

    // Appends markup in the format of the open run and of the review marks over it: insertions are underlined and
    // deletions struck out in the color of their author, reformatted text is bold and a commented range is tinted.
    mtd appendRun(source: string)
    {
        let look = ref .looks.items[.look]
        if not .marked() and not mayHoldComplexScript(source)
        {
            if not look.hidden
            {
                .paragraph += look.opening
                .paragraph += source
                .paragraph += look.closing
            }

            return
        }

        var run = look.run
        if not .openComments.isEmpty() and (run.highlight.isEmpty() or run.highlight == "none")
        {
            run.highlight = CommentTint
        }

        if .showMarkup and not .openChanges.isEmpty()
        {
            let change = ref .document.changes[.openChanges.back() - 1]
            run.color = change.color()
            if change.kind == .RunFormat
            {
                run.bold = .On
            }
            else if change.removes()
            {
                run.strike = .On
            }
            else
            {
                run.underline = .On
            }
        }

        run.appendHtml(ref .paragraph, source)
    }

    // Opens the change of a region at its first mark, and returns its number, or 0 when the region is unknown.
    mtd openChange(id: string)->u64
    {
        let found = .review.byId.tryFind(String.from(id))
        if not found or .document.changes.count >= Docx.MaxChanges
        {
            .document.simplified = true
            return 0
        }

        let region = ref .review.regions[found.value]
        if region.change
        {
            return region.change
        }

        var author = 0_u64
        while author < .authors.count and .authors[author] != region.author
        {
            author += 1
        }

        if author == .authors.count
        {
            .authors.add(region.author)
        }

        let paragraph = .document.paragraphs + 1
        .document.changes.add(Docx.Change{kind: region.kind,
                                          id: region.id,
                                          author: region.author,
                                          date: region.date,
                                          authorIndex: cast(u32, author),
                                          paragraph: paragraph,
                                          lastParagraph: paragraph,
                                          inTable: not .tables.isEmpty()})
        region.change = .document.changes.count
        return region.change
    }

    // Leaves the anchor that the change list leads to. Reformatted text also shows the number of its entry.
    mtd markChange(change: u64)
    {
        if not .showMarkup
        {
            return
        }

        let item   = ref .document.changes[change - 1]
        var anchor = Format.toString("<a id=\"%\"></a>", Docx.changeAnchor(change - 1))
        if item.kind == .RunFormat
        {
            anchor += Format.toString("<a href=\"#docx-change-entry-%\"><sup style=\"color:#%\">%</sup></a>", change, item.color(), change)
        }

        .appendMark(anchor)
    }

    // Marks stand in the open paragraph, or wait for the next one.
    mtd appendMark(markup: string)
    {
        .flushRun()
        if .tag.isEmpty()
        {
            .pendingMarks += markup
        }
        else
        {
            .paragraph += markup
        }
    }

    // Reads the text that a deletion took out of the body where its mark stands.
    mtd readDeletion(id: string) fail
    {
        let found = .review.byId.tryFind(String.from(id))
        if not found or .deletion.active
        {
            .document.simplified = true
            return
        }

        // A mark that repeats stands for the same text, which is read once.
        let region = .review.regions[found.value]
        let change = .openChange(id)
        if not change or not .showMarkup or region.change
        {
            return
        }

        .markChange(change)
        .openChanges.add(change)
        .deletion = {active: true, inline: not .tag.isEmpty(), depth: .depth}
        let opening = .deletion.inline ? .openingTag() : String{}
        let tag     = .tag
        let look    = .look
        var scan    = Package.Scanner.create(.source[region.start until region.end])
        var token: Package.Token
        while scan.next(ref token)
        {
            try .readToken(ref token)
        }

        if scan.damaged or .depth != .deletion.depth
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        .flushRun()
        if .deletion.inline and .tag.isEmpty()
        {
            // A deleted list or table closed the paragraph, whose text goes on below it.
            .tag           = tag
            .look          = look
            .paragraphAt   = .document.html.count
            .document.html += opening
        }

        .deletion = {}
        .closeChange(id)
    }

    mtd closeChange(id: string)
    {
        let found = .review.byId.tryFind(String.from(id))
        if not found
        {
            return
        }

        .flushRun()
        let change = .review.regions[found.value].change
        for index in .openChanges.count where .openChanges[index] == change
        {
            .openChanges.removeAt(index)
            break
        }
    }

    // Whether the element is a paragraph of the deleted text itself, which joins the text around its mark.
    mtd const inDeletedText()->bool => .deletion.active and .deletion.inline and .depth == .deletion.depth + 1 and .asides.isEmpty()

    // Notes and comments pause the text that refers to them, so that their paragraphs project on their own.
    mtd openAside(token: *const Package.Token) fail
    {
        .ensureParagraph()
        .flushRun()
        if .asides.count >= 8
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        var aside = Aside{depth: .depth, paragraphs: .document.paragraphs}
        if token.isElement("annotation")
        {
            aside.kind     = .Comment
            aside.name     = token.attribute("name") orelse ""
            aside.reply    = (token.attribute("parent-name") orelse "").count > 0
            aside.resolved = token.attribute("resolved") == "true"
        }
        else if token.attribute("note-class") == "endnote"
        {
            aside.kind = .Endnote
        }

        .pauseText()
        aside.openChanges  = #move .openChanges
        aside.openComments = #move .openComments
        .openChanges.clear()
        .openComments.clear()
        .asides.add(#move aside)
    }

    mtd closeAside()
    {
        var html  = .resumeText()
        var aside = .asides.popBack()
        let notes = aside.kind == .Comment ? ref .comments : aside.kind == .Endnote ? ref .endnotes : ref .footnotes
        .document.paragraphs = aside.paragraphs
        .heldBytes += html.count
        swap(ref aside.html, ref html)
        aside.index = notes.count + 1
        if aside.kind == .Comment and
           not aside.name.isEmpty() and
           not .review.ranged.tryFind(aside.name)
        {
            // Only the rest of the source tells whether the comment is about a range.
            .unsettled = true
        }

        .openChanges  = #move aside.openChanges
        .openComments = #move aside.openComments
        .appendRun(aside.referenceHtml())
        if aside.kind == .Comment and .review.ranged.tryFind(aside.name) and .openComments.count < 64
        {
            .openComments.add(aside.name)
        }

        notes.add(#move aside)
    }

    // The attribution of an aside stands outside its paragraphs.
    mtd asideField(token: *const Package.Token)->AsideField
    {
        if .asides.isEmpty() or not .tag.isEmpty() or .depth != .asides.back().depth + 1
        {
            return .None
        }

        if .asides.back().kind != .Comment
        {
            return token.isElement("note-citation") ? .Citation : .None
        }

        return token.isElement("creator") ? .Author : token.isElement("date") ? .Date : .None
    }

    mtd addAsideText(text: string) fail
    {
        let aside = .asides.backPtr()
        if text.count > 4096
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        switch #complete aside.field
        {
        case .None:     return
        case .Citation: aside.citation = text
        case .Author:   aside.author = text
        case .Date:     aside.date = text
        }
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
        if not .lateFloats.isEmpty()
        {
            .splitAtFloat()
        }

        .emitParagraph()
        .paragraph.clear()
        .tag.clear()
        .inlines.clear()
        .lineHeight = 0
    }

    // Appends the open paragraph to the projection, with the frames that float beside it.
    mtd emitParagraph()
    {
        .flowParagraph()
        .document.html += .paragraph.isEmpty() ? "<br>" : .paragraph.toString()
        .document.html += "</"
        .document.html += .tag
        .document.html += ">"
        if not .floats.isEmpty()
        {
            .document.html.insert(.paragraphAt, .floats.toString())
            .floats.clear()
        }

        .document.paragraphs += 1
        if .paused.isEmpty() and .tables.isEmpty()
        {
            .lines += 1 + cast(f64, .textChars) / LineCharacters
        }
    }

    // A frame whose offset from the paragraph is below its top lets the lines above it run the full width, so the
    // paragraph is cut at the line the frame reaches and the frame floats at the top of the rest.
    mtd splitAtFloat()
    {
        let below = String.from(.lateFloats.toString())
        let at    = .lateAt
        .lateFloats.clear()
        .lateAt = 0
        let text    = .paragraph.toString()
        let wrapped = wrapText(text, .charactersPerLine())
        let line    = cast(u64, Math.round(at / Math.max(.lineHeight, 1)))
        if .lineHeight <= 0 or line < 1 or line >= wrapped.lines
        {
            .floats += below
            return
        }

        let cut     = wrapped.breaks[line - 1]
        let tags    = openTags(text, cut)
        var opening = .openingTag()
        var head    = String.from(text[until cut])
        head += tags.closing
        var tail = tags.reopening
        tail       += text[cut to]
        .paragraph = head
        .emitParagraph()
        .document.paragraphs -= 1
        opening.removeBack(2)
        opening        += "text-indent:0;\">"
        .paragraphAt   = .document.html.count
        .document.html += opening
        .paragraph     = tail
        .floats        = below
        .spaceBefore   = 0
    }

    // The columns of a page fill by estimated height: Writer does not save where text overflows
    // from one column into the next, so the projection measures the text it has laid out.
    // Glyph and line factors track the serif and sans faces of the mementos. A frame beside the text lengthens the paragraph.
    mtd const measuring()->bool
    {
        return .layout.columns > 1 and
               (.layout.columnHeight() > 0 or .section.active) and
               .paused.isEmpty()
    }

    // The number of characters that fit on a line of the open paragraph: in a table cell, the cell's text width.
    mtd const charactersPerLine()->f64
    {
        let page  = .layout
        var width = page.columnWidth(Math.min(.pageColumn, page.columns - 1))
        if not .tables.isEmpty() and .cellWidth > 0
        {
            width = .cellWidth
        }
        else if .section.active
        {
            width = page.columnWidth(0)
        }

        return Math.max((width - .indent) / (.lineHeight / LineFactor * GlyphFactor), 1)
    }

    mtd beginMeasure(properties: *const Odf.Properties, label: *const Label)
    {
        let format = ref properties.paragraph
        let left   = label.placed ? label.left : (format.indentMask & 1 ? format.left : 0)
        .lineHeight  = .textSize() * LineFactor
        .indent      = cast(f64, left) / 20 + (format.indentMask & 2 ? cast(f64, format.right) / 20 : 0)
        .spaceBefore = format.before > 0 ? cast(f64, format.before) / 20 : 0
        .spaceAfter  = format.after > 0 ? cast(f64, format.after) / 20 : 0
        .textChars   = 0
        .frameBelow  = 0
        .frameBeside = 0
        .lateFloats.clear()
        .lateAt = 0
    }

    // The opening tag of the open paragraph, as startParagraph wrote it.
    mtd const openingTag()->String
    {
        let html = .document.html.toString()
        var end  = .paragraphAt
        while end < html.count and html[end] != '>'_u8
        {
            end += 1
        }

        return String.from(html[.paragraphAt to end])
    }

    // Starts the next column of the page with the open paragraph, before any of its text.
    mtd relocateParagraph()
    {
        let opening = .openingTag()
        .document.html.removeBack(.document.html.count - .paragraphAt)
        .nextColumn()
        .document.html += opening
    }

    // Opens the next column of the page where the estimate says the text overflows.
    mtd nextColumn()
    {
        .pageColumn += 1
        .fill       = 0
        .overflowed = true
        .document.simplified = true
        .syncColumns()
        .releasePageFrames(ref .document.html)
        .paragraphAt = .document.html.count
    }

    // Measures the open paragraph and keeps count of the column it fills. A paragraph that does not fit the room
    // left in a column continues at the top of the next one, from a line boundary with at least two lines on each
    // side, as Writer's orphan and widow control does. Writer saves neither the break nor the height, so the lines
    // come from wrapping the text at the width the column gives it.
    mtd flowParagraph()
    {
        if not .measuring() or .lineHeight <= 0
        {
            return
        }

        let page    = .layout
        let framed  = .frameBelow > 0 or .frameBeside > 0
        var wrapped = wrapText(.paragraph.isEmpty() ? "<br>" : .paragraph.toString(), .charactersPerLine())
        let inFlow  = .tables.isEmpty() and .rows.isEmpty() and not .section.active
        let room    = page.columnHeight()
        while inFlow and not framed and not .paragraph.isEmpty() and .pageColumn + 1 < page.columns
        {
            let fit = Math.max(Math.floor((room - .fill - .spaceBefore) / .lineHeight), 0)
            if wrapped.lines <= cast(u64, fit)
            {
                break
            }

            var head = cast(u64, fit)
            if wrapped.lines - head < 2
            {
                head = wrapped.lines > 2 ? wrapped.lines - 2 : 0
            }

            if head < 2
            {
                if .fill <= 0
                {
                    break
                }

                // Fewer than two lines fit, so the whole paragraph moves.
                .relocateParagraph()
                continue
            }

            // The head fills the column, and the rest continues at the top of the next, without the first-line indent.
            let text    = .paragraph.toString()
            let cut     = wrapped.breaks[head - 1]
            let tags    = openTags(text, cut)
            var opening = .openingTag()
            var tail    = tags.reopening
            tail += text[cut to]
            .document.html += text[until cut]
            .document.html += tags.closing
            .document.html += Format.toString("</%>", .tag)
            if not .floats.isEmpty()
            {
                .document.html.insert(.paragraphAt, .floats.toString())
                .floats.clear()
            }

            opening.removeBack(2)
            opening += "text-indent:0;\">"
            .nextColumn()
            .document.html += opening
            .paragraph     = tail
            .spaceBefore   = 0
            wrapped        = wrapText(.paragraph.toString(), .charactersPerLine())
        }

        let text   = cast(f64, wrapped.lines) * .lineHeight
        var height = Math.max(text, .frameBeside)
        if .frameBelow > 0
        {
            height = .frameBelow + (.textChars ? text : 0)
        }

        height += .spaceBefore + .spaceAfter
        if not .tables.isEmpty()
        {
            .cellHeight += height
        }
        else if .section.active
        {
            if .rows.isEmpty()
            {
                .section.blocks.add({.paragraphAt, height, .section.forced})
                .section.forced = false
            }
        }
        else
        {
            .fill += height
        }
    }

    // A paragraph that does not leave room for one more line starts the next column, unless the
    // column is the last of the page, which the saved soft page break closes.
    mtd overflowColumn()
    {
        let page = .layout
        let room = page.columnHeight()
        if not .measuring() or
           not .tables.isEmpty() or
           not .rows.isEmpty() or
           .section.active or
           .pageColumn + 1 >= page.columns or
           .fill + .lineHeight <= room
        {
            return
        }

        .pageColumn += 1
        .fill       = 0
        .overflowed = true
        .document.simplified = true
    }

    mtd startParagraph(token: *const Package.Token)
    {
        .finishParagraph()
        let properties = .styles.lookup(token.attribute("style-name") orelse "", .Paragraph)
        .document.simplified = .document.simplified or properties.limited
        let label = .placeLabel(token, properties)
        let shape = .paragraphLook(properties, ref label)
        .look = shape.look
        if not .openChanges.isEmpty() and .document.changes[.openChanges.back() - 1].text.count
        {
            // The list shows the paragraphs of a change apart.
            .document.changes[.openChanges.back() - 1].addText(" ")
        }

        .beginMeasure(properties, ref label)
        .overflowColumn()
        var level = properties.paragraph.heading()
        if token.isElement("h")
        {
            level = catch StrConv.toU32(token.attribute("outline-level") orelse "1") orelse 1
            level = Math.clamp(level, 1, 6)
        }

        .tag = ParagraphTags[level]
        let flowing = .paused.isEmpty()
        let master  = flowing and
                      properties.masterPage.count and
                      (not .document.paragraphs or properties.masterPage != .masterName)
        if .section.active and (master or properties.paragraph.pageBefore == .On)
        {
            .closeSection()
        }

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
        else if flowing and properties.paragraph.pageBefore == .On and .document.paragraphs
        {
            if .layout.columns <= 1
            {
                .document.html += "<hr>"
            }

            .advancePage()
        }
        else if flowing and properties.columnBreak and .document.paragraphs
        {
            .advanceColumn()
        }

        .syncColumns()
        .releasePageFrames(ref .document.html)
        .paragraphAt   = .document.html.count
        .document.html += "<"
        .document.html += .tag
        .document.html += " style=\""
        .document.html += shape.css
        .document.html += "\">"
        .appendLabel(ref label)
        if flowing and not .pendingMarks.isEmpty()
        {
            .paragraph += .pendingMarks
            .pendingMarks.clear()
        }
    }

    // The look of a paragraph of the style `properties` that stands where its label puts it.
    mtd paragraphLook(properties: *const Odf.Properties, label: *const Label)->*const ParagraphLook
    {
        if .looks.items.count > RunLooksLimit and .paused.isEmpty() and .inlines.isEmpty()
        {
            .looks.reset()
            .styled.clear()
        }

        // A label moves a paragraph by at most 31,680 twips.
        let place = label.placed ? Math.make32(cast #wrap(u16, label.left), cast #wrap(u16, label.first)) : 0_u32
        let key   = Math.make64((properties.id << 1) | (label.placed ? 1 : 0), place)
        if let known = .styled.tryFind(key)
        {
            return ref known.value
        }

        var format = properties.paragraph
        if label.placed
        {
            format.left       = label.left
            format.first      = label.first
            format.indentMask |= 5
        }

        // A highlight set on the paragraph's text paints behind the text, which every run carries,
        // and not behind the empty line or the whole block.
        var result: ParagraphLook
        result.look = .looks.derive(PlainLook, properties)
        let run   = ref .looks.items[result.look].run
        var block = deref run
        block.highlight.clear()
        var css = format.css()
        css += block.css()
        if run.bold == .On
        {
            css += "font-weight:bold;"
        }

        if run.italic == .On
        {
            css += "font-style:italic;"
        }

        Package.appendHtmlEscaped(ref result.css, css)
        return ref .styled.add(key, #move result).value
    }

    // The label of the paragraph that `token` opens, and the place of its text: the item of a list, or the number of
    // a heading. The first paragraph of an item shows its label, and the others stand at the margin of its text.
    mtd placeLabel(token: *const Package.Token, properties: *const Odf.Properties)->Label
    {
        func place(label: *Label, spot: Odf.LabelPlace)
        {
            label.placed = true
            label.left   = cast(s32, Math.round(Math.clamp(spot.left, -1584, 1584) * 20))
            label.first  = cast(s32, Math.round(Math.clamp(spot.first, -1584, 1584) * 20))
        }

        var result: #returntype
        let format   = ref properties.paragraph
        let ownLeft  = (format.indentMask & 1) != 0
        let ownFirst = (format.indentMask & 4) != 0
        let left     = ownLeft ? cast(f64, format.left) / 20 : 0
        let first    = ownFirst ? cast(f64, format.first) / 20 : 0
        if not .lists.isEmpty()
        {
            let depth = .lists.count - 1
            let list  = .lists.backPtr()
            var unstyled: Odf.ListStyle
            let style = list.style == Swag.U64.Max ? ref unstyled : ref .styles.labels[list.style]
            let level = style.level(depth)
            var spot  = level.place(left, first, ownLeft, ownFirst)
            if list.pending
            {
                let numbers = ref .listRuns[list.run]
                numbers.advance(style, depth, list.value, list.numbered)
                list.pending = false
                let text = style.label(numbers, depth)
                result = {text, .labelRoom(ref level, spot, text, properties), level.followed, level.run, level.picture, level.across, level.tall}
            }

            if result.text.isEmpty()
            {
                spot.first = ownFirst ? first : 0
            }

            place(ref result, spot)
            return result
        }

        if not token.isElement("h") or token.attribute("is-list-header") == "true"
        {
            return result
        }

        // A heading whose style names another list, or none, is out of the numbering of the outline.
        let depth = catch StrConv.toU64(token.attribute("outline-level") orelse "1") orelse 1
        if not depth or
           depth > Odf.ListLevels or
           not .styles.outline.levels[depth - 1].defined or
           (properties.listNamed and properties.listStyle != .styles.outline.name)
        {
            return result
        }

        let restart = token.attribute("restart-numbering") == "true" ? catch StrConv.toU32(token.attribute("start-value") orelse "1") orelse 1 : 0_u32
        .outline.advance(ref .styles.outline, depth - 1, restart, token.attribute("restart-numbering") == "true")
        let level = ref .styles.outline.levels[depth - 1]
        let text  = .styles.outline.label(ref .outline, depth - 1)
        if text.isEmpty()
        {
            return result
        }

        let spot = level.place(left, first, ownLeft, ownFirst)
        result = {text, .labelRoom(level, spot, text, properties), level.followed, level.run}
        place(ref result, spot)
        return result
    }

    // The width that a label takes before its text. The tab after a label that is wider than its own room ends at the
    // next default stop, counted from the margin of the text.
    mtd const labelRoom(level: *const Odf.ListLevel, spot: Odf.LabelPlace, text: string, properties: *const Odf.Properties)->f64
    {
        if not level.aligned or level.followed != "listtab" or not level.picture.isEmpty()
        {
            return spot.room
        }

        var units = 0.0_f64
        for c in text
        {
            units += c == '.' or c == ':' or c == ' ' or c == '(' or c == ')' ? 0.28 : 0.5
        }

        let size  = level.run.size ? level.run.size : properties.run.size ? properties.run.size : 24
        let start = spot.left + spot.first
        let end   = start + units * cast(f64, size) / 2
        if end <= start + spot.room + 1
        {
            return spot.room
        }

        let stops = Math.max(Math.floor((end - spot.left) / .styles.tabs) + 1, 1)
        return spot.left + stops * .styles.tabs - start
    }

    // Writes the label ahead of the text, over the room that the hanging first line leaves for it.
    mtd appendLabel(label: *const Label)
    {
        if label.text.isEmpty()
        {
            return
        }

        var escaped: String
        Package.appendHtmlEscaped(ref escaped, label.text)
        if label.room > 0
        {
            let numbers: Globalization.NumberFormatInfo
            .paragraph += Format.toString("<span style=\"display:inline-block;text-indent:0;min-width:%pt;box-sizing:border-box;padding-right:3pt;\">", numbers.format(label.room, 2))
        }

        var run = .looks.items[.look].run
        run.overlay(ref label.run)
        let across  = cast(u32, Math.round(Math.clamp(label.across, 0, 144) * 96 / 72))
        let tall    = cast(u32, Math.round(Math.clamp(label.tall, 0, 144) * 96 / 72))
        let picture = label.picture.isEmpty() ? String{} : .image(label.picture.toString(), across, tall, label.text.toString())
        if picture.isEmpty()
        {
            run.appendHtml(ref .paragraph, escaped)
        }
        else
        {
            .paragraph += picture
        }

        .textChars += label.text.count
        if label.room > 0
        {
            .paragraph += "</span>"
        }
        else if label.followed == "space" or label.followed == "listtab"
        {
            .paragraph += "&nbsp;"
        }
    }

    // Opens a list with new numbers, or with those of the list that it continues.
    mtd openList(token: *const Package.Token) fail
    {
        .finishParagraph()
        var list: OpenList
        list.name = token.attribute("style-name") orelse ""
        if list.name.isEmpty() and not .lists.isEmpty()
        {
            list.name = .lists.back().name
        }

        list.style = .styles.labelsOf(list.name)
        list.run   = Swag.U64.Max
        if not .lists.isEmpty()
        {
            list.run = .lists.back().run
        }
        else if let name = token.attribute("continue-list")
        {
            if let found = .listIds.tryFind(String.from(name))
            {
                list.run = found.value
            }
        }
        else if token.attribute("continue-numbering") == "true"
        {
            for index in .listRuns.count
            {
                let entry = .listRuns.count - 1 - index
                if .listRuns[entry].style == list.name
                {
                    list.run = entry
                    break
                }
            }
        }

        if list.run == Swag.U64.Max
        {
            if .listRuns.count >= 65_536 or .lists.count >= 64
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            list.run = .listRuns.count
            .listRuns.add({style: list.name})
        }

        let id = token.attribute("id") orelse ""
        if id.count and id.count <= 256 and .lists.isEmpty()
        {
            let key = String.from(id)
            if let known = .listIds.tryFind(key)
            {
                known.value = list.run
            }
            else
            {
                .listIds.add(key, list.run)
            }
        }

        .lists.add(#move list)
    }

    mtd openItem(token: *const Package.Token)
    {
        .finishParagraph()
        if .lists.isEmpty()
        {
            return
        }

        let list = .lists.backPtr()
        list.pending = token.isElement("list-item")
        let start = token.attribute("start-value")
        list.numbered = start != null
        list.value    = catch StrConv.toU32(start orelse "") orelse 1
    }

    mtd startCell(token: *const Package.Token) fail
    {
        .finishParagraph()
        let repeated = try .repeated(token, "number-columns-repeated")
        if .tables.isEmpty() or .tables.backPtr().rows.isEmpty() or .rows.isEmpty()
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        .cells.add(repeated)
        let table      = .tables.backPtr()
        let named      = token.attribute("style-name") orelse ""
        let look       = named.count ? String.from(named) : table.columnCell(table.cursor)
        let properties = .styles.lookup(look, .Cell)
        var columns    = catch StrConv.toU32(token.attribute("number-columns-spanned") orelse "1") orelse 0
        var rows       = catch StrConv.toU32(token.attribute("number-rows-spanned") orelse "1") orelse 0

        // Repeating a row whose cell also covers the next one needs a separate placement rule, because the
        // copies overlap the adjoining cells.
        let supported = columns and columns <= 256 and rows and (rows <= 1 or .rows.back().count <= 1)
        .document.simplified = .document.simplified or properties.limited or not supported
        if .tables.count == 1 and .measuring()
        {
            // The text of the cell is as wide as the columns it spans, less its padding.
            var width = 0.0_f64
            for column in table.cursor until Math.min(table.cursor + Math.max(columns, 1), cast(u32, table.widths.count))
            {
                width += table.widths[column]
            }

            .cellWidth   = width > 0 ? Math.max(width - properties.padLeft - properties.padRight, 1) : 0
            .cellPadding = properties.padTop + properties.padBottom + 1
            .cellHeight  = 0
            .cellRows    = rows
        }

        if not supported
        {
            columns = 1
            rows    = 1
        }

        var cell: TableCell
        cell.start   = .document.html.count
        cell.columns = columns
        cell.rows    = rows
        cell.count   = repeated.count
        cell.look    = properties.look
        cell.css     = properties.cellCss
        cell.top     = properties.padTop
        cell.bottom  = properties.padBottom
        table.cursor += columns * repeated.count
        table.open   = true
        table.cells.add(#move cell)
    }

    mtd startTable(token: *const Package.Token)
    {
        .finishParagraph()
        .syncColumns()
        let properties = .styles.lookup(token.attribute("style-name") orelse "", .Table)
        var table: Table
        table.width      = properties.tableWidth
        table.share      = properties.tableShare
        table.startAt    = .document.html.count
        table.css        = properties.cellCss
        table.separate   = properties.separate
        table.rightFirst = properties.rightFirst
        if not .tables.isEmpty() and .tables.backPtr().open
        {
            let holder = .tables.backPtr().cells.backPtr()
            table.inCell = true
            if token.attribute("is-sub-table") == "true"
            {
                table.fills   = true
                holder.filled = true
                for ref edge, side in holder.look.edges
                {
                    table.outside[side] = edge.kind != .None
                }
            }
        }

        .tables.add(#move table)
        .document.tables     += 1
        .document.simplified = .document.simplified or properties.limited
    }

    mtd startRow(token: *const Package.Token) fail
    {
        .finishParagraph()
        .measureColumns()
        let properties = .styles.lookup(token.attribute("style-name") orelse "", .Row)
        .rows.add(try .repeated(token, "number-rows-repeated"))
        if .tables.isEmpty()
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        let table = .tables.backPtr()
        table.cursor     = 0
        table.rowHeight  = 0
        table.rowMinimum = properties.rowHeight
        table.rows.add({first: table.cells.count,
                        count: .rows.back().count,
                        header: table.header,
                        css: properties.cellCss,
                        fill: properties.look.fill,
                        minimum: properties.rowHeight,
                        exact: properties.exact})
        .document.simplified = .document.simplified or properties.limited
    }

    // Replaces the contents of the cells by the markup of the table that they form.
    mtd finishTable() fail
    {
        .finishParagraph()
        .measureColumns()
        .closeCell()
        let table = .tables.popBack()
        let html  = try tableHtml(ref table, .document.html.toString(), .htmlLimit())
        .document.html.removeBack(.document.html.count - table.startAt)
        .document.html += html
        try .checkSize()
        if .tables.isEmpty() and .paused.isEmpty()
        {
            .lines += cast(f64, table.rows.count)
        }

        if .tables.isEmpty() and .measuring()
        {
            // The rows give the table its height, and a balanced section takes the whole table as a block.
            if .section.active
            {
                .section.blocks.add({table.startAt, table.height, .section.forced})
                .section.forced = false
            }
            else
            {
                .fill += table.height
            }
        }
    }

    mtd closeCell()
    {
        let table = .tables.backPtr()
        if table.open
        {
            table.cells.backPtr().end = .document.html.count
            table.open = false
        }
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
            count = Math.min(count, Math.max(1024 - Math.min(table.columns, 1024), 1))
            count = Math.min(count, 256)
            .document.simplified = true
        }

        .document.simplified = .document.simplified or properties.limited
        table.columns        += count
        table.hints.add({properties.cellCss, properties.relWidth, count, properties.columnWidth, token.attribute("default-cell-style-name") orelse ""})
    }

    // Writer lays the columns out by their relative shares when every column has one, and by
    // their saved widths otherwise.
    mtd measureColumns()
    {
        if .tables.isEmpty() or .tables.backPtr().flushed
        {
            return
        }

        let table = .tables.backPtr()
        table.flushed = true
        var total  = 0.0_f64
        var shared = not table.hints.isEmpty()
        var points = 0.0_f64
        var count  = 0_u32
        for hint in table.hints
        {
            total  += hint.share * cast(f64, hint.count)
            shared = shared and hint.share > 0
            points += hint.points * cast(f64, hint.count)
            count  += hint.count
        }

        // The estimate of the table height needs a width for each column: the authored table width shared by the
        // relative widths, else the authored widths, else the column the table sits in.
        if .measuring()
        {
            let page  = .layout
            let area  = page.columnWidth(.section.active ? 0 : Math.min(.pageColumn, page.columns - 1))
            var width = table.width > 0 ? table.width : (table.share > 0 ? area * table.share / 100 : 0.0_f64)
            if width <= 0
            {
                width = points > 0 ? points : area
            }

            for hint in table.hints
            {
                for _ in hint.count
                {
                    if shared
                    {
                        table.widths.add(width * hint.share / total)
                    }
                    else if hint.points > 0
                    {
                        table.widths.add(hint.points * (table.width > 0 and points > 0 ? table.width / points : 1.0_f64))
                    }
                    else
                    {
                        table.widths.add(width / cast(f64, Math.max(count, 1)))
                    }
                }
            }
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
        if .section.active
        {
            return
        }

        if page.columns <= 1 and .columnsOpen and .rows.isEmpty() and .tables.isEmpty()
        {
            .closeColumns()
        }

        if page.columns <= 1 or
           not .rows.isEmpty() or
           not .paused.isEmpty() or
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
                .columnsOpen   = false
            }
        }

        if not .columnsOpen
        {
            .document.html += "<div style=\"display:flex;align-items:flex-start;\">"
            .columnsOpen   = true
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

    // A text section with columns lays its blocks out beside each other. The projection collects them and
    // places them where the section ends, since Writer balances the text over the columns.
    mtd openSection(token: *const Package.Token, depth: u64)
    {
        let properties = .styles.lookup(token.attribute("style-name") orelse "", .Section)
        if not properties.section.valid or properties.section.columns <= 1
        {
            return
        }

        .finishParagraph()
        if .section.active or
           .layout.columns > 1 or
           not .paused.isEmpty() or
           not .rows.isEmpty() or
           not .tables.isEmpty()
        {
            .document.simplified = true
            return
        }

        .closeColumns()
        .section.active  = true
        .section.depth   = depth
        .section.start   = .document.html.count
        .section.forced  = false
        .section.outer   = .layout
        .layout.columns  = properties.section.columns
        .layout.gap      = properties.section.gap
        .layout.declared = properties.section.declared
        .layout.shares   = properties.section.shares
        .layout.starts   = properties.section.starts
        .layout.ends     = properties.section.ends
    }

    mtd closeSection()
    {
        if not .section.active
        {
            return
        }

        .finishParagraph()
        var section = #move .section
        .section = {}
        if section.blocks.isEmpty()
        {
            .layout = section.outer
            return
        }

        let assigned = section.assign(.layout.columns)
        let source   = String.from(.document.html.toString()[section.start to])
        .document.html.removeBack(.document.html.count - section.start)
        .document.html += "<div style=\"display:flex;align-items:flex-start;\">"
        var block = 0_u64
        for column in .layout.columns
        {
            .openColumn(column)
            if column == 0 and section.blocks[0].start > section.start
            {
                .document.html += source.toString()[until section.blocks[0].start - section.start]
            }

            while block < section.blocks.count and assigned[block] == column
            {
                let begin = section.blocks[block].start - section.start
                let stop  = block + 1 < section.blocks.count ? section.blocks[block + 1].start - section.start : source.count
                .document.html += source.toString()[begin until stop]
                block += 1
            }

            .document.html += "</div>"
        }

        .document.html += "</div>"
        .layout        = section.outer
    }

    // A page that ends a column layout leaves a rule before the single column that follows it.
    mtd pageRule(changed: bool)
    {
        if changed and .columnsOpen and .layout.columns <= 1 and .rows.isEmpty() and .tables.isEmpty()
        {
            .closeColumns()
            .document.html += "<hr>"
        }
    }

    mtd closeColumns()
    {
        if .columnsOpen
        {
            .document.html += "</div></div>"
            .columnsOpen   = false
        }
    }

    // A column break in the last column continues on the next page.
    mtd advanceColumn()
    {
        if .section.active
        {
            // The blocks of a section are placed when it ends.
            .section.forced = true
            return
        }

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

    // Counts what the copies of a cell or a row add. The end of the table writes them.
    mtd repeatContent(item: Repeated) fail
    {
        if item.count <= 1
        {
            return
        }

        .document.paragraphs += (.document.paragraphs - item.paragraphs) * (item.count - 1)
        .document.images     += (.document.images - item.images) * (item.count - 1)
        .document.omitted    += (.document.omitted - item.omitted) * (item.count - 1)
        try .checkSize()
    }

    mtd image(path: string, width, height: u32, description: string)->String
    {
        return Odf.imageHtml(.fileName, .archive, path, width, height, description, ref .encodedBytes)
    }

    // Sets the open paragraph and the projection aside, for content that projects its own paragraphs.
    mtd pauseText()
    {
        var paused: PausedParagraph
        .swapTexts(ref paused)
        paused.look     = .look
        paused.inlines  = #move .inlines
        paused.start    = .paragraphAt
        paused.lateAt   = .lateAt
        paused.lists    = #move .lists
        paused.measures = [.lineHeight, .indent, .spaceBefore, .spaceAfter, cast(f64, .textChars), .frameBelow, .frameBeside]
        .heldBytes      += paused.html.count + paused.paragraph.count
        .paused.add(#move paused)
        .inlines.clear()
        .lists.clear()
    }

    // Exchanges the open texts with those of `paused`. Moving a `String` over another one would copy its bytes, and the
    // projection is long.
    mtd swapTexts(paused: *PausedParagraph)
    {
        swap(ref .document.html, ref paused.html)
        swap(ref .paragraph, ref paused.paragraph)
        swap(ref .tag, ref paused.tag)
        swap(ref .runText, ref paused.runText)
        swap(ref .floats, ref paused.floats)
        swap(ref .lateFloats, ref paused.below)
    }

    // Returns what was projected since `pauseText`, and goes back to the paused paragraph.
    mtd resumeText()->String
    {
        .finishParagraph()
        var paused = .paused.popBack()
        .heldBytes -= Math.min(.heldBytes, paused.html.count + paused.paragraph.count)
        .swapTexts(ref paused)
        .look        = paused.look
        .inlines     = #move paused.inlines
        .paragraphAt = paused.start
        .lateAt      = paused.lateAt
        .lists       = #move paused.lists
        .lineHeight  = paused.measures[0]
        .indent      = paused.measures[1]
        .spaceBefore = paused.measures[2]
        .spaceAfter  = paused.measures[3]
        .textChars   = cast(u64, paused.measures[4])
        .frameBelow  = paused.measures[5]
        .frameBeside = paused.measures[6]
        return #move paused.html
    }

    mtd openBox()
    {
        .pauseText()
        .frames.backPtr().boxOpen = true
    }

    mtd closeBox()
    {
        var text  = .resumeText()
        let frame = .frames.backPtr()
        swap(ref frame.text, ref text)
        frame.boxOpen = false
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

    // A run-through frame covers its text at the authored offsets from the paragraph, from the character it is
    // anchored to, or from the page, which the first paragraph of that page and column stands for.
    mtd const runsThrough(frame: *const Frame)->bool
    {
        if frame.style.wrap != "run-through" or
           (frame.anchor != "paragraph" and frame.anchor != "char" and frame.anchor != "page") or
           frame.measure <= 0
        {
            return false
        }

        let across = frame.style.placement.isEmpty() or frame.style.placement == "from-left"
        return across and frame.placed and .fromParagraphTop(frame)
    }

    // The frame's vertical offset, when there is none, or when it measures from its paragraph or, for a frame
    // anchored to a page, from the page or its text area.
    mtd const fromParagraphTop(frame: *const Frame)->bool
    {
        if not frame.placedUp
        {
            return true
        }

        let from = frame.style.placeUpFrom
        if frame.style.placeUp != "from-top"
        {
            return false
        }

        if frame.anchor == "page"
        {
            return from.isEmpty() or from == "page" or from == "page-content"
        }

        return from.isEmpty() or
               from == "paragraph" or
               from == "paragraph-content" or
               from == "char" or
               from == "line"
    }

    // The distance of a covering frame from the top of the paragraph that releases it: its authored offset, less the
    // margin of the page for an offset from the page edge, and a line for each full line of text before its character.
    mtd const coverTop(frame: *const Frame, perLine, lineHeight: f64)->f64
    {
        var top = frame.placedUp ? frame.y : 0
        if frame.anchor == "page" and (frame.style.placeUpFrom.isEmpty() or frame.style.placeUpFrom == "page")
        {
            top -= .layout.valid ? .layout.top : 0
        }
        else if frame.anchor == "char" and perLine > 0
        {
            top += Math.floor(cast(f64, .textChars + .runText.count) / perLine) * lineHeight
        }

        return top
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

        // A page frame whose page and column are those of the open paragraph sits with that paragraph. The others wait
        // for the first paragraph of their page and column.
        let here = onPage and
                   over and
                   not .tag.isEmpty() and
                   (frame.page == 0 or frame.page == .pageNumber) and
                   column == Math.min(.pageColumn, page.columns - 1)
        var coverLeft = offset
        var coverUp   = 0.0_f64
        if over
        {
            let size    = .textSize()
            let perLine = Math.max(area / (size * GlyphFactor), 1)
            coverUp = .coverTop(frame, perLine, size * LineFactor)
            if here and .measuring()
            {
                // The estimate of the text above the paragraph gives its distance from the top of the column.
                coverUp -= .fill
            }

            if frame.anchor == "char" and (frame.style.placeFrom == "char" or frame.style.placeFrom.isEmpty())
            {
                // The text before the character pushes the frame along the line.
                let before = cast(f64, .textChars + .runText.count)
                coverLeft += (before - Math.floor(before / perLine) * perLine) * size * GlyphFactor
            }
        }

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

        // How far below the top of its paragraph the frame starts. The line of its character adds to an offset that the
        // file measures from that character.
        var below = 0.0_f64
        if (frame.anchor == "paragraph" or frame.anchor == "char") and
           frame.placedUp and
           .fromParagraphTop(frame)
        {
            below = frame.y
            if frame.anchor == "char" and (frame.style.placeUpFrom == "char" or frame.style.placeUpFrom == "line")
            {
                let size = .textSize()
                below += .coverTop(frame, Math.max(area / (size * GlyphFactor), 1), size * LineFactor) - frame.y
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
                                   numbers.format(coverLeft, 3),
                                   numbers.format(coverUp, 3))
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

        if not over and
           not side.count and
           below > 0
        {
            // A block frame starts below the offset its file records and pushes the text down.
            css += Format.toString("margin-top:%pt;", numbers.format(below, 3))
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

        .document.simplified = .document.simplified or
                               (frame.style.wrap == "run-through" and not over) or
                               frame.style.limited
        if onPage and not here and .pageFrames.count < 512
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
        else if side.count and below > 0 and .lateFloats.isEmpty()
        {
            // The text above the frame runs the full width, so the frame waits for the line it reaches.
            .lateFloats = box
            .lateAt     = below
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

        var frame = .frames.popBack()
        .lines += Math.max(frame.extent, 0) / LineExtent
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

    // Reads one token of the text, of a header or of the text that a deletion took out.
    mtd readToken(token: *const Package.Token) fail
    {
        if token.kind == .Start
        {
            .depth += 1
            try .startElement(token)
        }
        else if token.kind == .Text and .bodyDepth != Swag.U64.Max and .skipDepth == Swag.U64.Max
        {
            try .readText(token.text.toString())
        }

        if token.kind == .End or token.empty
        {
            if not .depth
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            try .endElement(token)
        }

        try .checkSize()
    }

    mtd readText(text: string) fail
    {
        if .titleDepth != Swag.U64.Max and not .frames.isEmpty()
        {
            .frames.backPtr().description += text
            if .frames.backPtr().description.count > 1024
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }
        }
        else if not .asides.isEmpty() and .asides.back().field != .None
        {
            try .addAsideText(text)
        }
        else if not .tag.isEmpty()
        {
            .runText += text
            if not .openChanges.isEmpty() and .paused.isEmpty()
            {
                let change = ref .document.changes[.openChanges.back() - 1]
                change.addText(text)
                change.lastParagraph = .document.paragraphs + 1
            }
        }
    }

    mtd startElement(token: *const Package.Token) fail
    {
        if token.isElement("body")
        {
            .bodyDepth = .depth
            .sawBody   = true
        }
        else if .skipDepth == Swag.U64.Max and .bodyDepth != Swag.U64.Max
        {
            if token.isElement("scripts") or
               token.isElement("script") or
               token.isElement("event-listeners") or
               token.isElement("tracked-changes") or
               token.isElement("binary-data") or
               (.textPreview and token.isElement("image")) or
               (token.isElement("section") and (token.attribute("display") == "none" or token.attribute("is-hidden") == "true"))
            {
                .skipDepth = .depth
            }
            else if token.isElement("note") or token.isElement("annotation")
            {
                if .textPreview
                {
                    .skipDepth = .depth
                }
                else
                {
                    try .openAside(token)
                }
            }
            else if .asideField(token) != .None
            {
                .asides.backPtr().field = .asideField(token)
            }
            else if token.isElement("annotation-end")
            {
                .flushRun()
                let name = token.attribute("name") orelse ""
                for index in .openComments.count where .openComments[index] == name
                {
                    .openComments.removeAt(index)
                    break
                }
            }
            else if token.isElement("change-start") and not .textPreview
            {
                .flushRun()
                let change = .openChange(token.attribute("change-id") orelse "")
                if change
                {
                    .markChange(change)
                    .openChanges.add(change)
                }
            }
            else if token.isElement("change-end")
            {
                .closeChange(token.attribute("change-id") orelse "")
            }
            else if token.isElement("change") and not .textPreview
            {
                try .readDeletion(token.attribute("change-id") orelse "")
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

                .skipDepth = .depth
            }
            else if token.isElement("section")
            {
                .openSection(token, .depth)
            }
            else if token.isElement("p") or token.isElement("h")
            {
                if .inDeletedText()
                {
                    .deletion.paragraphs += 1
                }

                if not .inDeletedText() or .deletion.paragraphs > 1 or .tag.isEmpty()
                {
                    .startParagraph(token)
                }
            }
            else if token.isElement("span") or token.isElement("a")
            {
                .flushRun()
                var item       = Inline{name: token.name, look: .look}
                let properties = .styles.lookup(token.attribute("style-name") orelse "", .Text)
                .look = .looks.derive(.look, properties)
                .document.simplified = .document.simplified or properties.limited
                if token.isElement("a")
                {
                    let href   = token.attribute("href") orelse ""
                    let inside = href.count > 0 and href[0] == '#'_u8
                    item.link = inside or Package.safeExternalTarget(href)
                    if item.link
                    {
                        .paragraph += "<a href=\""
                        Package.appendHtmlEscaped(ref .paragraph, href)
                        .paragraph += inside ? "\">" : "\" rel=\"noopener noreferrer\">"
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

                for _ in count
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

                frame.measure  = width.valid ? width.value : 0
                frame.extent   = height.valid ? height.value : 0
                frame.x        = offset.valid ? offset.value : 0
                frame.placed   = offset.valid
                frame.y        = raise.valid ? raise.value : 0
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

                // Writer saved the break where a page ended, and the next page takes the master that follows.
                var changed   = false
                let following = .styles.nextOf(.masterName.toString())
                if not following.isEmpty() and not .section.active
                {
                    let found = .styles.layoutOf(following.toString())
                    if found.found
                    {
                        changed     = found.page.columns != .layout.columns
                        .layout     = found.page
                        .masterName = following
                    }
                }

                if .tag.isEmpty()
                {
                    .pageRule(changed)
                    .syncColumns()
                    .releasePageFrames(ref .document.html)
                }
                else if .paragraph.isEmpty() and .runText.isEmpty()
                {
                    // The break opens the paragraph, so all of it belongs to the new page.
                    let opening = .openingTag()
                    .document.html.removeBack(.document.html.count - .paragraphAt)
                    .pageRule(changed)
                    .syncColumns()
                    .releasePageFrames(ref .document.html)
                    .paragraphAt   = .document.html.count
                    .document.html += opening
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
                    .titleDepth = .depth
                }
            }
            else if token.isElement("table")
            {
                .startTable(token)
            }
            else if token.isElement("table-column")
            {
                .readColumn(token)
            }
            else if token.isElement("table-header-rows")
            {
                if not .tables.isEmpty()
                {
                    .tables.backPtr().header = true
                }
            }
            else if token.isElement("table-row")
            {
                try .startRow(token)
            }
            else if token.isElement("table-cell")
            {
                try .startCell(token)
            }
            else if token.isElement("covered-table-cell")
            {
                // The spanning origin represents the occupied slot. Covered cells may
                // retain saved content for later editing, which is hidden in Writer.
                if not .tables.isEmpty()
                {
                    .tables.backPtr().cursor += catch StrConv.toU32(token.attribute("number-columns-repeated") orelse "1") orelse 1
                }

                .skipDepth = .depth
            }
            else if token.isElement("list")
            {
                try .openList(token)
            }
            else if token.isElement("list-item") or token.isElement("list-header")
            {
                .openItem(token)
            }
        }
    }

    mtd endElement(token: *const Package.Token) fail
    {
        if .skipDepth == .depth
        {
            .skipDepth = Swag.U64.Max
        }
        else if .skipDepth == Swag.U64.Max and .bodyDepth != Swag.U64.Max
        {
            if not .asides.isEmpty() and .asides.back().depth == .depth
            {
                .closeAside()
            }
            else if token.isElement("p") or token.isElement("h")
            {
                if not .inDeletedText()
                {
                    .finishParagraph()
                }
            }
            else if (token.isElement("span") or token.isElement("a")) and not .inlines.isEmpty()
            {
                .flushRun()
                let item = .inlines.popBack()
                if item.link
                {
                    .paragraph += "</a>"
                }

                .look = item.look
            }
            else if token.isElement("section") and .section.active and .section.depth == .depth
            {
                .closeSection()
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
                if .tables.count == 1 and .cellRows <= 1
                {
                    .tables.backPtr().rowHeight = Math.max(.tables.backPtr().rowHeight, .cellHeight + .cellPadding)
                }

                .closeCell()
                try .repeatContent(.cells.popBack())
            }
            else if token.isElement("table-row") and not .rows.isEmpty()
            {
                .finishParagraph()
                if .tables.count == 1
                {
                    let table = .tables.backPtr()
                    table.height += Math.max(table.rowHeight, table.rowMinimum) * cast(f64, .rows.back().count)
                }

                try .repeatContent(.rows.popBack())
            }
            else if token.isElement("table-header-rows")
            {
                if not .tables.isEmpty()
                {
                    .tables.backPtr().header = false
                }
            }
            else if token.isElement("table") and not .tables.isEmpty()
            {
                try .finishTable()
            }
            else if (token.isElement("list-item") or token.isElement("list-header")) and not .lists.isEmpty()
            {
                .finishParagraph()
                .lists.backPtr().pending = false
            }
            else if token.isElement("list") and not .lists.isEmpty()
            {
                .finishParagraph()
                discard .lists.popBack()
            }
        }

        if not .asides.isEmpty() and .depth == .asides.back().depth + 1
        {
            .asides.backPtr().field = .None
        }

        if .titleDepth == .depth
        {
            .titleDepth = Swag.U64.Max
        }

        if .bodyDepth == .depth
        {
            .bodyDepth = Swag.U64.Max
        }

        .depth -= 1
    }

    mtd begin()
    {
        .looks.reset()
        .document.html = ""
        .layout        = .styles.page
        .masterName    = .styles.first
    }

    // Projects the first blocks of a source that can stop anywhere between two tokens.
    //
    // No later text changes the markup of a finished block, so the result is what the whole projection begins with. A
    // block that the source does not finish, or that `unsettled` tells about, is left out.
    mtd readOpening()->Document fail
    {
        .begin()
        var scan          = Package.Scanner.create(.source)
        var token: Package.Token
        var settled       = 0_u64
        var insideColumns = false
        while .lines < OpeningLines * .layout.columns and scan.next(ref token)
        {
            if Swag.isCancelled()
            {
                return {}
            }

            try .readToken(ref token)
            if .unsettled
            {
                break
            }

            if .tag.isEmpty() and
               .paused.isEmpty() and
               .tables.isEmpty() and
               .frames.isEmpty() and
               not .section.active
            {
                settled       = .document.html.count
                insideColumns = .columnsOpen
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        if not .document.paragraphs or not settled
        {
            return {}
        }

        // An open note or text box keeps the text around it in the first paused paragraph.
        let html = .paused.isEmpty() ? .document.html.toString() : .paused[0].html.toString()
        var result: #returntype
        result.html = html[until settled]
        if insideColumns
        {
            result.html += "</div></div>"
        }

        .setPaper(ref result)
        return result
    }

    mtd read()->Document fail
    {
        .begin()
        var scan = Package.Scanner.create(.source)
        var token: Package.Token
        while scan.next(ref token)
        {
            if .textPreview and Swag.isCancelled()
            {
                return {}
            }

            try .readToken(ref token)
            if .textPreview and
               .document.paragraphs >= richThumbnailParagraphLimit() and
               .tag.isEmpty() and
               .paused.isEmpty()
            {
                while not .tables.isEmpty()
                {
                    try .finishTable()
                }

                .closeSection()
                .closeColumns()
                return #move .document
            }
        }

        .finishParagraph()
        .closeSection()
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

        if .footnotes.count or .endnotes.count or .comments.count
        {
            .document.html += asidesHtml(.footnotes.toSlice(), texts().ui_Footnotes)
            .document.html += asidesHtml(.endnotes.toSlice(), texts().ui_Endnotes)
            .document.html += asidesHtml(.comments.toSlice(), texts().ui_Comments)
        }

        if .showMarkup
        {
            .document.html += Docx.changesHtml(.document.changes.toSlice())
        }

        if scan.damaged or
           not .asides.isEmpty() or
           not .sawBody or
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

        .document.simplified = .document.simplified or .styles.page.limited
        .setPaper(ref .document)
        return #move .document
    }

    // Gives the text of `document` the paper of the first page.
    mtd const setPaper(document: *Document)
    {
        let page = ref .styles.page
        document.readingWidth  = page.pageWidthCssPixels()
        document.readingHeight = page.valid and page.height > 0 ?
                                 cast(f32, Math.clamp(page.height * 4 / 3, 320, 1600)) :
                                 document.readingWidth * 1.25
        .layOnPaper(ref document.html)
    }

    mtd const layOnPaper(body: *String)
    {
        let background   = .styles.pageColor.isEmpty() ? String.from("FFFFFF") : .styles.pageColor
        let insets       = .styles.page.cssInsets()
        var html: String = "<html><head><style>p,h1,h2,h3,h4,h5,h6{margin:0;font-size:inherit;font-weight:normal}table{border-collapse:collapse}td{vertical-align:top}section h2{font-size:14pt;font-weight:bold;margin:18pt 0 6pt}</style></head><body style=\"padding:"
        html += insets.toString()
        html += ";box-sizing:border-box;"
        let rgb  = catch StrConv.toU32(Format.toString("0x%", background)) orelse 0xFFFFFF_u32
        let luma = ((rgb >> 16) & 255) * 299 + ((rgb >> 8) & 255) * 587 + (rgb & 255) * 114
        html += Format.toString("background-color:#%;color:#%\">", background, luma < 128000 ? "FFFFFF" : "202024")
        body.insert(0, html.toString())
        deref body += "</body></html>"
    }
}
