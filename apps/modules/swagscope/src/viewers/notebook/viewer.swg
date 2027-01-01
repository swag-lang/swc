#global internal
#global namespace Viewers.Notebook

using Core, Gui, Pixel, Core.Errors

private func fileLimit()->u64 => Hardware.memoryShare(256 * 1024 * 1024_u64)
func cellTextLimit()->u64 => Hardware.memoryShare(64 * 1024_u64)
func previewFileLimit()->u64 => Hardware.memoryShare(512 * 1024_u64)
private alias NotebookDecoder = Serialization.Decoder!{Serialization.Read.Json}

// The supported, inert subset of a Jupyter notebook. Unknown JSON properties, including widget
// state and executable metadata, are skipped by the strict JSON reader.
struct MimeData
{
    #[Serialization.Key("text/plain")]
    textPlain: Array!{String}
    #[Serialization.NoSerialize]
    hasOmittedRepresentation: bool
    #[Serialization.NoSerialize]
    hasRasterRepresentation: bool
    #[Serialization.NoSerialize]
    hasHtmlRepresentation: bool
    #[Serialization.NoSerialize]
    png: String
    #[Serialization.NoSerialize]
    jpeg: String
    #[Serialization.NoSerialize]
    html: String
}

impl Serialization.ISerialize for MimeData
{
    mtd impl read(_: Serialization.IDecoder)->bool fail                                                  => false
    mtd impl write(_: Serialization.IEncoder)->bool fail                                                 => false
    mtd impl readElement(_: Swag.TypeValue, _: maybe *void, _: Serialization.IDecoder)->bool fail        => false
    mtd impl writeElement(_: Swag.TypeValue, _: maybe *const void, _: Serialization.IEncoder)->bool fail => false

    mtd impl postRead(_: maybe *void, decoder: Serialization.IDecoder) fail
    {
        if decoder is NotebookDecoder as json
        {
            .hasOmittedRepresentation = not json.serializer.objectHasOnlyProperties(["text/plain", "image/png", "image/jpeg", "text/html"])
            if let source = try json.serializer.objectPropertySource("image/png")
            {
                .hasRasterRepresentation = true
                .png = readStoredRaster(source)
            }

            if let source = try json.serializer.objectPropertySource("image/jpeg")
            {
                .hasRasterRepresentation = true
                .jpeg = readStoredRaster(source)
            }

            if let source = try json.serializer.objectPropertySource("text/html")
            {
                .hasHtmlRepresentation = true
                .html = readMimeText(source, cellTextLimit())
            }
        }
    }
}

struct StoredOutput
{
    #[Serialization.Key("output_type")]
    outputType: String
    text:       Array!{String}
    traceback:  Array!{String}
    #[Serialization.Key("ename")]
    errorName: String
    #[Serialization.Key("evalue")]
    errorValue: String
    data:       MimeData
}

struct Cell
{
    #[Serialization.Key("cell_type")]
    cellType: String
    #[Serialization.Key("execution_count")]
    executionCount: String
    source:         Array!{String}
    outputs:        Array!{StoredOutput}
    #[Serialization.NoSerialize]
    attachments: String
}

impl Serialization.ISerialize for Cell
{
    mtd impl read(_: Serialization.IDecoder)->bool fail                                                  => false
    mtd impl write(_: Serialization.IEncoder)->bool fail                                                 => false
    mtd impl readElement(_: Swag.TypeValue, _: maybe *void, _: Serialization.IDecoder)->bool fail        => false
    mtd impl writeElement(_: Swag.TypeValue, _: maybe *const void, _: Serialization.IEncoder)->bool fail => false

    mtd impl postRead(_: maybe *void, decoder: Serialization.IDecoder) fail
    {
        if .cellType != "markdown"
        {
            return
        }

        if decoder is NotebookDecoder as json
        {
            if let source = try json.serializer.objectPropertySource("attachments")
            {
                .attachments = source
            }
        }
    }
}

struct KernelMetadata
{
    #[Serialization.Key("display_name")]
    displayName: String
    name:        String
    language:    String
}

struct LanguageMetadata
{
    name:    String
    version: String
}

struct NotebookMetadata
{
    kernelspec: KernelMetadata
    #[Serialization.Key("language_info")]
    languageInfo: LanguageMetadata
}

struct Document
{
    cells:    Array!{Cell}
    metadata: NotebookMetadata
    nbformat: u32
}

private func quotedEnd(source: string, start: u64)->u64
{
    var at = start + 1
    while at < source.count
    {
        if source[at] == '\\'
        {
            at += 2
            continue
        }

        if source[at] == '"'
        {
            return at
        }

        at += 1
    }

    return Swag.U64.Max
}

private func decodeJsonKey(token: string)->String fail
{
    var reader: Serialization.Read.Json
    try reader.startRead(token)
    return try reader.readNative!{String}()
}

// Names the fields [[normalizeSources]] rewrites.
private func isNormalizedField(name: string)->bool
{
    return name == "source" or name == "text" or name == "text/plain" or name == "execution_count"
}

// Normalizes scalar cell sources, stream texts and text/plain MIME values to the array form used by the
// document model. Execution counts become strings so both the usual integer and JSON null remain
// distinguishable in the reader. This lexical transformation leaves all other validation to the
// strict JSON decoder.
private func normalizeSources(source: string)->String
{
    var result: String
    var copiedUntil = 0_u64
    var at = 0_u64
    while at < source.count
    {
        if source[at] != '"'
        {
            at += 1
            continue
        }

        let end = quotedEnd(source, at)
        if end == Swag.U64.Max
        {
            break
        }

        var field        = source[at + 1 until end]
        let escapedField = field.count <= "execution_count".count * 6 and Utf8.contains(field, '\\'_rune)
        if not escapedField and not isNormalizedField(field)
        {
            at = end + 1
            continue
        }

        var colon = end + 1
        while colon < source.count and
              (source[colon] == ' ' or
               source[colon] == '\t' or
               source[colon] == '\r' or
               source[colon] == '\n')
        {
            colon += 1
        }

        if colon >= source.count or source[colon] != ':'
        {
            at = end + 1
            continue
        }

        var decodedField: String
        if escapedField
        {
            // JSON can spell the same field name with escapes. Leave invalid keys to the decoder.
            decodedField = catch decodeJsonKey(source[at until end + 1]) orelse String{}

            field = decodedField.toString()
            if not isNormalizedField(field)
            {
                at = end + 1
                continue
            }
        }

        var value = colon + 1
        while value < source.count and
              (source[value] == ' ' or
               source[value] == '\t' or
               source[value] == '\r' or
               source[value] == '\n')
        {
            value += 1
        }

        if value >= source.count
        {
            at = end + 1
            continue
        }

        if field == "execution_count"
        {
            var valueEnd = value
            if source[value] == 'n' and source[value until Math.min(value + 4, source.count)] == "null"
            {
                valueEnd += 4
            }
            else
            {
                if source[value] == '-'
                {
                    valueEnd += 1
                }

                let digitsStart = valueEnd
                while valueEnd < source.count and Latin1.isDigit(source[valueEnd])
                {
                    valueEnd += 1
                }

                if valueEnd == digitsStart
                {
                    at = end + 1
                    continue
                }
            }

            if valueEnd < source.count and not Utf8.contains(" \t\r\n,}", source[valueEnd])
            {
                at = end + 1
                continue
            }

            result      += source[copiedUntil until value]
            result      += "\""
            result      += source[value until valueEnd]
            result      += "\""
            copiedUntil = valueEnd
            at          = copiedUntil
            continue
        }

        if value >= source.count or source[value] != '"'
        {
            at = end + 1
            continue
        }

        let valueEnd = quotedEnd(source, value)
        if valueEnd == Swag.U64.Max
        {
            break
        }

        result      += source[copiedUntil until value]
        result      += "["
        result      += source[value until valueEnd + 1]
        result      += "]"
        copiedUntil = valueEnd + 1
        at          = copiedUntil
    }

    result += source[copiedUntil until source.count]
    return result
}

// Parses and validates a bounded UTF-8 notebook without interpreting code or rich output.
func parseNotebook(source: string)->Document fail
{
    if source.count > fileLimit()
    {
        fail UnsupportedFormatError{"Notebook is too large to open"}
    }

    var decoder: NotebookDecoder
    let normalized = normalizeSources(source)
    let decoded    = try decoder.readAll!{Document}(cast([..] const u8, normalized))
    var result     = #move deref decoded
    Memory.delete(decoded)
    return result
}

internal func joinLines(lines: Array!{String})->String
{
    var result: #returntype
    for line in lines
    {
        result += deref line
    }

    return result
}

private func loadPreviewDocument(fileName: string)->Document fail
{
    if Swag.isCancelled()
    {
        return {}
    }

    var stream = try File.openRead(fileName)
    let size   = try stream.size()
    let limit = previewFileLimit()
    if size > limit
    {
        return {}
    }

    let input = try stream.readUtf8Chunk(limit + 4)
    if input.count != size or (try stream.size()) != size or Swag.isCancelled()
    {
        return {}
    }

    let json = Utf8.startsWith(input, "\uFEFF") ? input.toString()[3 to] : input.toString()
    return try parseNotebook(json)
}

func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    let doc = catch loadPreviewDocument(fileName) { return {} }
    if doc.cells.isEmpty()
    {
        return {}
    }

    let markdown = renderMarkdown(ref doc)
    return try MarkdownText.renderMarkdownThumbnail(markdown, maxSide, colors)
}

// Keeps Markdown shaping and the document model bounded even when a single cell/output is huge.
internal func boundedText(source: string)->String
{
    let limit = cellTextLimit()
    if source.count <= limit
    {
        return String.from(source)
    }

    var end = limit
    while end and (source[end] & 0xC0) == 0x80
    {
        end -= 1
    }

    return Format.toString("%\n\n[Cell text truncated at % KiB.]", source[0 until end], limit / 1024)
}

// Chooses a Markdown fence longer than any backtick run in the content, so notebook text cannot
// terminate its code block and turn stored source into markup.
private func codeFence(source: string)->String
{
    var run, longest: u64
    for c in source
    {
        if c == '`'
        {
            run     += 1
            longest = Math.max(longest, run)
        }
        else
        {
            run = 0
        }
    }

    let fenceLength = Math.max(3, longest + 1)
    var fence: String
    for _ in fenceLength
    {
        fence += '`'
    }

    return fence
}

private func fenced(source: string)->String
{
    let fence = codeFence(source)
    var result: String = fence
    result += "text\n"
    result += source
    if source.count and source[source.count - 1] != '\n'
    {
        result += "\n"
    }

    result += fence
    return result
}

// The first two lines cover both ATX and underlined headings.
private func startsWithHeading(source: string)->bool
{
    let text       = Latin1.trim(source)
    let firstBreak = Utf8.indexOf(text, '\n'_rune)
    let end        = firstBreak < text.count ? Math.min(Utf8.indexOf(text, '\n'_rune, firstBreak + 1), text.count) : text.count
    let headings   = Markdown.parseHeadings(text[until end])
    return not headings.isEmpty() and headings[0].sourceOffset == 0
}

// Converts notebook cells to a reading document with bounded stored rasters and flat tables.
//
// `images` receives the saved images, which the text then names by index as
// [[Gui.Markdown.Source]] describes. Without it the text holds their encoded bytes.
func renderMarkdown(document: *const Document, images: maybe *Array!{String} = null)->String
{
    let labels = texts()
    var result:  #returntype
    var rasters: SavedRasterBudget
    rasters.images = images
    var tableBytes = 1024 * 1024_u64
    for cell, index in document.cells
    {
        let number = index + 1
        if cell.cellType == "markdown"
        {
            let source = markdownSafe(boundedText(joinLines(cell.source).toString()).toString(), cell.attachments, ref rasters)
            if not startsWithHeading(source.toString())
            {
                result += Format.toString("## %\n\n", Format.toString(labels.ui_MarkdownCell, number))
            }

            result += source
            result += "\n\n"
            continue
        }

        if cell.cellType == "code"
        {
            let source = boundedText(joinLines(cell.source).toString())
            let count  = cell.executionCount.isEmpty() or cell.executionCount == "null" ? " " : cell.executionCount.toString()
            result += Format.toString("## % · %\n\n%\n\n",
                                      Format.toString(labels.ui_CodeCell, number),
                                      Format.toString(labels.ui_In, count),
                                      fenced(source.toString()))
            for output in cell.outputs
            {
                let mimeOutput = output.outputType == "display_data" or output.outputType == "execute_result"
                var rich       = mimeOutput ? rasters.render(ref output.data, labels.ui_SavedRaster) : String{}
                if mimeOutput and
                   rich.isEmpty() and
                   output.data.html.count and
                   output.data.html.count <= tableBytes
                {
                    tableBytes -= output.data.html.count
                    rich       = Markdown.tableFromHtml(output.data.html)
                }

                var plainText = joinLines(output.text)
                if not plainText.count
                {
                    plainText = joinLines(output.data.textPlain)
                }

                let plain = boundedText(plainText.toString())
                let trace = boundedText(joinLines(output.traceback).toString())
                if not rich.isEmpty()
                {
                    result += Format.toString("**%**\n\n%\n\n", labels.ui_Output, rich)
                }
                else if plain.count
                {
                    result += Format.toString("**%**\n\n", labels.ui_Output)
                    result += fenced(plain.toString())
                    result += "\n\n"
                }

                if trace.count or output.errorName.count or output.errorValue.count
                {
                    var errorText: String = output.errorValue
                    if trace.count
                    {
                        errorText += Format.toString("\n%", trace)
                    }

                    let error = boundedText(errorText.toString())
                    result += Format.toString("**% · %**\n\n%\n\n", labels.ui_Error, output.errorName, fenced(error.toString()))
                }

                if output.data.hasOmittedRepresentation or
                   ((output.data.hasRasterRepresentation or output.data.hasHtmlRepresentation) and rich.isEmpty()) or
                   (not mimeOutput and
                    not plain.count and
                    not trace.count and
                    not output.errorName.count and
                    not output.errorValue.count)
                {
                    result += Format.toString("**%** · %\n\n", labels.ui_RichOmitted, labels.ui_RichOmittedDetail)
                }
            }

            continue
        }

        // Raw or future cell kinds remain visible as inert source with an explicit type label.
        let source = boundedText(joinLines(cell.source).toString())
        result += Format.toString("## %\n\n%\n\n", Format.toString(labels.ui_RawCell, cell.cellType, number), fenced(source.toString()))
    }

    var metadata = Format.toString("nbformat: %\n", document.nbformat)
    if not document.metadata.kernelspec.displayName.isEmpty()
    {
        metadata += Format.toString("%: %\n", labels.ui_Kernel, boundedText(document.metadata.kernelspec.displayName.toString()))
    }

    if not document.metadata.kernelspec.name.isEmpty()
    {
        metadata += Format.toString("%: %\n", labels.ui_KernelId, boundedText(document.metadata.kernelspec.name.toString()))
    }

    if not document.metadata.kernelspec.language.isEmpty()
    {
        metadata += Format.toString("%: %\n", labels.ui_KernelLanguage, boundedText(document.metadata.kernelspec.language.toString()))
    }

    if not document.metadata.languageInfo.name.isEmpty()
    {
        metadata += Format.toString("%: %\n", labels.ui_Language, boundedText(document.metadata.languageInfo.name.toString()))
    }

    if not document.metadata.languageInfo.version.isEmpty()
    {
        metadata += Format.toString("%: %\n", labels.ui_LanguageVersion, boundedText(document.metadata.languageInfo.version.toString()))
    }

    result += Format.toString("## %\n\n", labels.ui_Metadata)
    result += fenced(metadata.toString())
    result += "\n\n"

    return result
}

private func pluginProbe(content: Viewer.ProbeContent)->bool
{
    if content.head.count < 2 or content.head[0] != '{'
    {
        return false
    }

    let head = cast(string, content.head)
    return Utf8.contains(head, "\"cells\"") and Utf8.contains(head, "\"nbformat\"")
}

// One notebook and the reading document made from it, both prepared away from the interface.
struct Reading
{
    document: Document
    source:   Markdown.Source
    headings: Array!{DocumentHeading}
}

private impl Reading
{
    func load(fileName: string)->Reading fail
    {
        let source   = try File.readAllText(fileName)
        var document = try parseNotebook(source)
        return render(#move document)
    }

    // Writes the reading document in the current language.
    func render(document: #move Document)->Reading
    {
        var result: #returntype
        result.document    = #move document
        result.source.text = renderMarkdown(ref result.document, ref result.source.images)
        result.headings    = Markdown.parseHeadings(result.source.text)
        return result
    }
}

// Retains the decoded notebook so a language change can reword its generated reading without
// reopening the file. The outline always addresses the current rendered source.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd:    Wnd
    document:     Document
    cellCount:    u64
    load:         Viewer.BackgroundLoad!{Reading}
    rewording:    bool     // Whether the load rewrites the shown document for another language.
    services:     Viewer.HostServices
    markdown:     maybe *Markdown.View
    search:       DocumentSearch
    late outline: *DocumentOutline
}

impl Panel
{
    mtd countText()->String
    {
        return .cellCount == 1 ? String.from(texts().ui_OneCell) : Format.toString(texts().ui_Cells, .cellCount)
    }

    // Rewrites the reading for the current language, keeping the shown one until it is ready.
    mtd reword()
    {
        if .load.started
        {
            // The document is with the running load, whose end starts over.
            .rewording = true
            return
        }

        .rewording = false
        .load.start(func|panel = me|()->Reading fail => Reading.render(#move panel.document), me)
    }

    mtd showReading(reading: *Reading)
    {
        // The notebook can be closed while its file is still loading.
        if .isPendingDestroy
        {
            return
        }

        var heading  = Swag.U64.Max
        var focused  = false
        var padding: Math.Vector4
        let replaced = .markdown != null
        if .markdown
        {
            // The worker reads the text that the shown view owns.
            .search.stop()
            let offset = .markdown.readingOffset()
            for entry, index in .outline.headings where entry.sourceOffset <= offset
            {
                heading = index
            }

            focused = .markdown.hasFocus()
            padding = .markdown.padding
            .markdown.destroyNow()
        }

        let view = Markdown.View.createSource(me, #move reading.source, Markdown.Style.theme())
        with view
        {
            .dockStyle   = .Center
            .padding     = padding
            .sigScrolled += func|panel = me|(_) { panel.outline.followOpenReading() }
        }

        .document  = #move reading.document
        .cellCount = .document.cells.count
        .markdown  = view
        .search.open(me, func|view|(cursor, text)->bool => readSearchText(view, cursor, text))
        .outline.publish(reading.headings.toSlice())
        .applyLayout()
        if heading < reading.headings.count
        {
            discard view.revealHeading(reading.headings[heading].sourceOffset)
        }

        if focused
        {
            view.setFocus()
        }

        .outline.followOpenReading()
        .services.showDetails(me, .countText())
        .services.informationChanged(me)
        if replaced
        {
            .services.searchChanged(me)
        }
    }

    // Returns the search of the whole notebook as it reads: cell sources, saved text and tables. A cell
    // cut at its display limit is searched up to there. A match names the block of text that holds it.
    mtd searchApi()->Viewer.SearchApi
    {
        with var result = .search.api()
        {
            .revealMatch = func|panel = me|(match, _)->bool
            {
                return panel.markdown != null and panel.markdown.revealText(match.major, match.offset, match.length)
            }

            .matchBounds = func|panel = me|(_, bounds)->bool
            {
                return panel.markdown != null and panel.markdown.searchMatchRect(bounds)
            }

            .clear = func|panel = me|()
            {
                panel.search.clear()
                panel.markdown?.clearSearchHighlight()
            }
        }

        return result
    }
}

// Reads the next blocks on the search worker.
private func readSearchText(view: *Markdown.View, cursor: *u64, result: *SearchText)->bool
{
    let source = view.sourceText()
    if deref cursor >= source.count
    {
        return false
    }

    var part = Markdown.readText(source, cursor)
    result.text = #move part.text
    for block in part.blocks
    {
        result.places.add({block.sourceOffset, block.start})
    }

    return true
}

impl IWnd for Panel
{
    mtd impl onDestroyEvent(_: *DestroyEvent) => .search.stop()

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .reword()
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .search.claim(evt)
        {
            return
        }

        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        var reading: Reading
        let failure = .load.finishDiagnostic(ref reading)
        if failure.kind != .None
        {
            .services.failed(me, ref failure)
            return
        }

        .outline.preparing = false

        .showReading(ref reading)
        if .rewording
        {
            .reword()
        }

        .services.loadingChanged(me)
    }
}

func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "notebook"
        .staticName   = "Notebook"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Notebook)
        .create       = ref createViewer
        .thumbnail    = ref loadThumbnail
        .probe        = ref pluginProbe
        .textual      = true
        .smokeFixture = "ipynb/field-notes.ipynb"
        .addSelectors(".ipynb")
    }

    return result
}

func createViewer(host: Viewer.Host)
{
    let fileName = host.fileName()
    let info     = catch File.info(fileName)
    {
        host.reject(texts().ui_InfoFailed)
        return
    }

    if info.size > fileLimit()
    {
        host.reject(texts().ui_TooLarge)
        return
    }

    with let panel = Wnd.create!{Panel}(host.contentParent(), "scope.notebook")
    {
        .backgroundStyle = .View
        .services        = host.services()
    }

    host.attachView(panel)
    with panel.outline = DocumentOutline.create(host)
    {
        .preparing = true
        .follow    = func|panel|()
        {
            if let view = panel.markdown
            {
                panel.outline.markReading(view.readingOffset(), atEnd: view.readingProgress() >= 1)
            }
        }

        .sigSelected += func|panel|(_, offset)
        {
            if let view = panel.markdown
            {
                discard view.revealHeading(offset)
            }
        }

        .refresh()
    }

    host.setSearch(panel.searchApi())
    panel.load.start(fileName, ref Reading.load, panel)

    with var lifecycle: Viewer.LifecycleApi
    {
        .isLoading = func|panel|()->bool
        {
            return panel.load.isPending() or not panel.markdown or panel.markdown.isLoading()
        }

        .needsLoadingOverlay = func|panel|()->bool
        {
            return not panel.markdown or panel.markdown.readingOffset() == Swag.U64.Max
        }

        .retire = func|panel|()->bool
        {
            let loaded   = panel.load.retire()
            let searched = panel.search.retire()
            return loaded and searched
        }
    }

    host.setLifecycle(lifecycle)
}
