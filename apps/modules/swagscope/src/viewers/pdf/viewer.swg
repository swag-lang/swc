#global internal
#global namespace Viewers.PdfDocument

using Core, Pixel, Gui

// Offers the page surface for a document that carries the PDF header, whatever it is called.
private func pluginProbe(content: Viewer.ProbeContent)->bool => content.startsWith("%PDF-")

// Describes the PDF viewer to the host.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "pdf"
        .staticName   = "PDF"
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Pdf)
        .create       = ref createViewer
        .thumbnail    = ref loadThumbnail
        .probe        = ref pluginProbe
        .smokeFixture = "pdf/sample.pdf"
        .addSelectors(".pdf")
    }

    return result
}

// Rasterizes the first page through the PDF viewer's own page engine.
private func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    var reader = try Pdf.Reader.open(fileName)
    if not reader.pageCount()
    {
        fail Errors.InvalidFormatError{texts().err_NoPage}
    }

    return try renderPreviewPage(ref reader, 0, maxSide, tile: true)
}

// Renders a page with the same pixel bound for a tile or a selection preview.
func renderPreviewPage(reader: *Pdf.Reader, index: u64, maxSide: u32, tile = false)->Image fail
{
    var page = try reader.loadPage(index, allowPartial: true)
    if Swag.isCancelled()
    {
        return {}
    }

    var region = Math.Rectangle{0, 0, page.width, page.height}

    // A long receipt rendered whole leaves too few pixels across the first lines of a tile.
    if tile and page.height > 2 * page.width
    {
        region.height = page.width
    }

    let largest = Math.max(region.width, region.height, 1)
    let side    = Math.max(maxSide, 1_u32)
    var scale   = cast(f32, side) / largest
    if Math.ceil(largest * scale) > cast(f32, side)
    {
        scale *= 1 - Math.ConstF32.Epsilon
    }

    return try page.render({scale: scale,
                            maxDimension: cast(s32, side),
                            maxPixels: cast(u64, side) * side,
                            sourceRect: region})
}

// What the details line says about a document: its length, the size of its first page, and the
// title and author it declares.
struct DocumentFacts
{
    pageCount: u64
    pageSize:  Math.Point     // In points, or zero when the first page has no readable box.
    title:     String
    author:    String
}

private enum PasswordState
{
    None
    Required
    Rejected
}

// What opening a PDF produces: the reader, its first page, its outline, and its facts.
struct ViewerContent
{
    reader:        Pdf.Reader
    page:          Pdf.Page
    facts:         DocumentFacts
    xmp:           MediaInfoData
    xmpPacket:     Array!{u8}
    outline:       Array!{Pdf.OutlineEntry}
    labels:        Array!{String}     // Page labels the document gives, or empty when it gives none.
    fileIdentity:  String
    passwordState: PasswordState
}

// A small, independent render window used by the page rail. Images are capped by both
// the number of pages requested and the pixel budget in loadThumbnailBatch.
struct ThumbnailBatch
{
    first:    u64
    rotation: u32     // The quarter turns the images were drawn with.
    images:   Array!{Image}
}

private const ThumbnailSide  = 192_u32
private const PageExportDpi  = 300_u32
private const MaxExportPages = 50_u64

private const ExportPageCommand         = "scope.pdf.exportPage"
private const ExportRangeCommand        = "scope.pdf.exportRange"
private const ExportMetadataCommand     = "scope.pdf.exportXmpPacket"
private const ExtractAttachmentsCommand = "scope.pdf.extractAttachments"
private const ExtractImagesCommand      = "scope.pdf.extractImages"

private struct ExportOptions
{
    path:  String
    dpi:   u32 = PageExportDpi
    page:  u64
    range: String
}

private struct ExportMetadataOptions
{
    #[CommandLine.ArgParams(help: "XMP file to write.")]
    path: String
}

private struct ExtractOptions
{
    #[CommandLine.ArgParams(help: "Folder that receives the files.")]
    path: String
}

struct PageRange
{
    first: u64
    last:  u64
}

// Parses an inclusive one-based range such as `3-7`, refusing reversed, out-of-document, or
// oversized selections before any destination is touched.
func parsePageRange(source: string, pageCount: u64, result: *PageRange)->bool
{
    let text = Latin1.trim(source)
    let dash = Utf8.indexOf(text, '-'_rune)
    if dash == Swag.U64.Max or not dash or dash + 1 >= text.count
    {
        return false
    }

    let firstText = Latin1.trim(text[0 until dash])
    let lastText  = Latin1.trim(text[dash + 1 to])
    var firstResult: #decltype(expect StrConv.parseU64(firstText))
    var lastResult:  #decltype(expect StrConv.parseU64(lastText))
    var firstError:  Swag.Error
    var lastError:   Swag.Error
    catch { firstResult = try StrConv.parseU64(firstText) } into firstError
    catch { lastResult = try StrConv.parseU64(lastText) } into lastError
    if firstError.value() != null or
       lastError.value() != null or
       firstResult.eat != firstText.count or
       lastResult.eat != lastText.count or
       firstResult.ovf or
       lastResult.ovf or
       not firstResult.value or
       lastResult.value < firstResult.value or
       lastResult.value > pageCount or
       lastResult.value - firstResult.value + 1 > MaxExportPages
    {
        return false
    }

    result.first = firstResult.value - 1
    result.last  = lastResult.value - 1
    return true
}

// Uses the PDF page renderer at a fixed, explicit print resolution rather than capturing the
// scaled viewer widget. The raster budget bounds unusually large authored page boxes.
func renderPageAtDpi(fileName: string, index: u64, dpi: u32)->Image fail
{
    var reader = #move try Pdf.Reader.open(fileName)
    return try renderPageAtDpi(ref reader, index, dpi)
}

private func renderPageAtDpi(reader: *Pdf.Reader, index: u64, dpi: u32)->Image fail
{
    if dpi < 36 or dpi > 1200
    {
        fail Errors.UnsupportedFormatError{"PDF export DPI is outside the supported range"}
    }

    if index >= reader.pageCount()
    {
        fail Errors.InvalidFormatError{texts().err_NoPage}
    }

    var page  = try reader.loadPage(index)
    let scale = cast(f32, dpi) / 72
    return try page.render({scale: scale, maxDimension: 16_384, maxPixels: 64 * 1024 * 1024})
}

internal func writePdfExport!{T}(target: string, bytes: *const T) fail
{
    let folder    = Path.directoryName(target) orelse "."
    let temporary = Path.combine(folder, Format.toString(".swag-pdf-%.tmp", Guid128.random()))
    defer discard catch File.delete(temporary)
    try File.writeAllBytes(temporary, deref bytes)
    try File.move(target, temporary)
}

private func writePageImage(image: *const Image, target: string, refuseExisting = false) fail
{
    if refuseExisting and File.exists(target)
    {
        fail Errors.InvalidFormatError{texts().ui_ExportExists}
    }

    let encoded = try Png.encode(deref image)
    try writePdfExport(target, ref encoded)
}

// Writes a rendered page through a temporary PNG and replaces the destination only on success.
func savePagePng(fileName, target: string, index: u64, dpi: u32 = PageExportDpi)->String fail
{
    let image = try renderPageAtDpi(fileName, index, dpi)
    try writePageImage(ref image, target)
    return String.from(target)
}

func pageRangeFileName(folder, stem: string, index: u64)->String
    => Path.combine(folder, Format.toString("%-page-%.png", stem, index + 1))

// Renders the selected bounded range sequentially, retaining only one full-resolution page at a
// time. Existing outputs are rejected up front so a partial overwrite cannot destroy older work.
func savePageRange(fileName, folder, stem: string, first, last: u64, dpi: u32)->String fail
{
    var reader = #move try Pdf.Reader.open(fileName)
    return try savePageRange(ref reader, folder, stem, first, last, dpi)
}

private func savePageRange(reader: *Pdf.Reader, folder, stem: string, first, last: u64, dpi: u32)->String fail
{
    if dpi < 36 or dpi > 1200 or first > last or last - first + 1 > MaxExportPages
    {
        fail Errors.InvalidFormatError{texts().ui_InvalidExportRange}
    }

    if last >= reader.pageCount()
    {
        fail Errors.InvalidFormatError{texts().ui_InvalidExportRange}
    }

    for index in first until last + 1
    {
        let target = pageRangeFileName(folder, stem, index)
        if File.exists(target)
        {
            fail Errors.InvalidFormatError{texts().ui_ExportExists}
        }
    }

    for index in first until last + 1
    {
        if Swag.isCancelled()
        {
            return ""
        }

        var page  = try reader.loadPage(index)
        let image = try page.render({scale: cast(f32, dpi) / 72, maxDimension: 16_384, maxPixels: 64 * 1024 * 1024})
        try writePageImage(ref image, pageRangeFileName(folder, stem, index), refuseExisting: true)
    }

    return Format.toString("%–% · % DPI", first + 1, last + 1, dpi)
}

internal func loadThumbnailBatch(view: *const PdfView, first, end: u64)->ThumbnailBatch
{
    var result: #returntype
    result.first = first
    result.images.resize(end - first)
    var reader = catch view.forkReader() orelse Pdf.Reader{}
    result.rotation = reader.rotation()
    for index in first until Math.min(end, reader.pageCount())
    {
        if Swag.isCancelled()
        {
            break
        }

        var page = catch reader.loadPage(index, allowPartial: true) orelse Pdf.Page{}

        if page.width <= 0 or page.height <= 0
        {
            continue
        }

        // The rasterizer rounds point dimensions upward.
        let side  = cast(f32, ThumbnailSide - 2)
        let scale = side / Math.max(page.width, page.height, 1)
        result.images[index - first] = catch page.render({scale: scale,
                                                          maxDimension: cast(s32, ThumbnailSide),
                                                          maxPixels: cast(u64, ThumbnailSide) * ThumbnailSide}) orelse Image{}
    }

    return result
}

struct PdfLoadingProgress
{
    // One atomic publication keeps the phase and percentage from the same observation.
    snapshot: u64
}

private impl PdfLoadingProgress
{
    mtd publish(phase: Viewer.LoadingPhase, percent = -1_s32)
    {
        Atomic.set(ref .snapshot, Math.make64(cast(u32, phase), cast #bit(u32, percent)))
    }

    mtd read()->Viewer.LoadingProgress
    {
        let current = Atomic.get(ref .snapshot)
        var phase   = Viewer.LoadingPhase.Opening
        switch cast(u32, current >> 32)
        {
        case cast(u32, Viewer.LoadingPhase.CopyingDocument):  phase = .CopyingDocument
        case cast(u32, Viewer.LoadingPhase.IndexingDocument): phase = .IndexingDocument
        case cast(u32, Viewer.LoadingPhase.ReadingFirstPage): phase = .ReadingFirstPage
        }

        return {phase, percent: cast #bit(s32, cast(u32, current & 0xFFFF_FFFF_u64))}
    }
}

private func loadViewerContent(fileName: string, progress: *PdfLoadingProgress, password: [..] u8)->ViewerContent fail
{
    var result: #returntype
    let identity     = viewerFileIdentity(fileName)
    let copyProgress = func|progress|(completed, total: u64)->bool
    {
        if Swag.isCancelled()
        {
            return false
        }

        if total and completed == total
        {
            progress.publish(.IndexingDocument)
        }
        else
        {
            let percent = total ? cast(s32, cast(f64, completed) / cast(f64, total) * 100) : -1
            progress.publish(.CopyingDocument, percent)
        }

        return true
    }

    scope
    {
        defer Crypto.secureClear(password)
        result.reader = #move catch Pdf.Reader.open(fileName, snapshotProgress: copyProgress, password: password) as error
        {
            if error is Pdf.PasswordError as credential
            {
                result.passwordState = credential.rejected ? .Rejected : .Required
                return result
            }

            fail error
        }
    }

    if Swag.isCancelled()
    {
        return result
    }

    if identity == viewerFileIdentity(fileName)
    {
        result.fileIdentity = identity
    }

    result.outline = result.reader.loadOutline()
    result.labels  = result.reader.loadPageLabels()
    if not result.reader.pageCount()
    {
        fail Errors.InvalidFormatError{texts().err_NoPage}
    }

    if Swag.isCancelled()
    {
        return result
    }

    progress.publish(.ReadingFirstPage)

    // A first page that cannot be read leaves the view to decode and report it, so the other
    // pages stay reachable.
    result.page = #move catch result.reader.loadPage(0, includeLinks: true, allowPartial: true) orelse {}

    let metadata = result.reader.metadata()
    with result.facts
    {
        .pageCount = result.reader.pageCount()
        .pageSize  = catch result.reader.pageSize(0) orelse {}
        .title     = String.from(Latin1.trim(metadata.title.toString()))
        .author    = String.from(Latin1.trim(metadata.author.toString()))
    }

    var xmpOutcome: Swag.Error
    result.xmpPacket = #move catch result.reader.loadXmpPacket(maxBytes: XmpPacketLimit) into xmpOutcome orelse {}
    if xmpOutcome.value()
    {
        result.xmp.add(.Unavailable, Format.toString(mediaInfoStrings().xmpPacketError, Viewer.failureText(xmpOutcome.value())))
    }
    else if not result.xmpPacket.isEmpty()
    {
        result.xmp.addXmpPacket(result.xmpPacket.toSlice(), copyValues: true)
    }

    return result
}

// Names a page size the way a reader asks for paper: a standard format in either orientation,
// or its millimetres otherwise.
func paperText(size: Math.Point)->String
{
    let papers: [6] { name: string, width: f32, height: f32 } = [
        {name: "A3",      width: 842, height: 1191},
        {name: "A4",      width: 595, height: 842},
        {name: "A5",      width: 420, height: 595},
        {name: "Letter",  width: 612, height: 792},
        {name: "Legal",   width: 612, height: 1008},
        {name: "Tabloid", width: 792, height: 1224}]

    let shortSide = Math.min(size.x, size.y)
    let longSide  = Math.max(size.x, size.y)
    for paper in papers where Math.abs(shortSide - paper.width) <= 3 and Math.abs(longSide - paper.height) <= 3
    {
        return String.from(paper.name)
    }

    const MillimetresPerPoint = 25.4_f32 / 72
    return Format.toString("% × % mm", cast(u32, Math.round(size.x * MillimetresPerPoint)), cast(u32, Math.round(size.y * MillimetresPerPoint)))
}

// Builds the details line of a document in the active language.
func detailsText(facts: *const DocumentFacts)->String
{
    var result: #returntype = "PDF"
    if facts.pageSize.x > 0 and facts.pageSize.y > 0
    {
        result += " · "
        result += paperText(facts.pageSize)
    }

    if not facts.title.isEmpty()
    {
        result += " · "
        result += facts.title
    }

    if not facts.author.isEmpty()
    {
        result += " · "
        result += facts.author
    }

    return result
}

// The PDF viewer: the page view, its page and zoom controls, and the document outline.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd:        Wnd
    details:          String
    facts:            DocumentFacts
    xmp:              MediaInfoData
    xmpPacket:        Array!{u8}
    services:         Viewer.HostServices
    load:             Viewer.BackgroundLoad!{ViewerContent}
    loadingProgress:  PdfLoadingProgress
    failure:          Viewer.FailureDiagnostic
    private password: Array!{u8}     // Owned only until the loading worker finishes authentication.
    passwordState:    PasswordState
    canAskPassword:   bool
    passwordDialog:   maybe *FormDlg
    retiringPassword: bool
    locked:           maybe *StackLayoutCtrl
    lockedLabel:      maybe *Label
    unlockButton:     maybe *PushButton
    outline:          maybe *DocumentOutline
    bookmarks:        Array!{Pdf.OutlineEntry}
    pageLabels:       Array!{String}     // Labels the document gives its pages, one per page, or empty.
    history:          Viewer.History!{PdfReadingPosition}
    fileName:         String
    fileIdentity:     String
    thumbnailTask:    Swag.Task!{ThumbnailBatch}
    pageExportTask:   Swag.Task!{String}
    pageExporting:    bool
    pageExportPath:   String
    pageExportFolder: String
    pageExportStem:   String
    pageExportFirst:  u64
    pageExportLast:   u64
    pageExportDpi:    u32 = PageExportDpi
    pageExportRange:  bool
    pageExportToast:  maybe *Toast
    omissionNoticed:  bool     // Whether the one notice about content left out of a page was shown.
    components:       Pdf.Inventory     // The passive components the document lists, once read.
    componentsRead:   bool
    previewTextures:  Array!{Texture}
    thumbnailStart:   u64
    using navigation: DocumentPageNavigation

    using steps: Viewer.PageSteps
    edges:       Viewer.PageEdges

    late
    {
        commands:         *Wnd
        info:             *Wnd
        pdfView:          *PdfView
        exportPageButton: *IconButton
        pageLabel:        *IconButton
        zoomLabel:        *IconButton
    }
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = (Utf8.startsWith(evt.id, "scope.pdf.") or evt.id == "scope.viewer.zoomReset") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .load.task.cancel()
        .load.task.wait()
        .clearPassword()
        .clearThumbnails()
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .previousButton.toolTip   = appStrings().ui_PreviousPage
            .nextButton.toolTip       = appStrings().ui_NextPage
            .zoomLabel.toolTip        = texts().ui_ZoomMenu
            .exportPageButton.toolTip = texts().ui_ExportPageShort
            .translateNavigation(texts().ui_Thumbnails, texts().ui_Bookmarks)
            .lockedLabel?.setText(texts().ui_PasswordRequired)
            .unlockButton?.setText(texts().ui_UnlockPdf)
            .unlockButton?.fitWidthToLabel()
            .refreshNavigation()
            if .facts.pageCount
            {
                .details = detailsText(ref .facts)
                .services.showDetails(me, .details)
            }
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if evt.task == ref .pageExportTask
        {
            .pageExportTask.waitSubmission(evt.submission)
            if evt.submission != .pageExportTask.currentSubmission() or not .pageExportTask.isDone()
            {
                return
            }

            .finishPageExport()
            return
        }

        if evt.task == ref .thumbnailTask
        {
            .thumbnailTask.waitSubmission(evt.submission)
            if evt.submission != .thumbnailTask.currentSubmission() or not .thumbnailTask.isDone()
            {
                return
            }

            var loadErrorOutcome: Swag.Error
            var batch: ThumbnailBatch
            catch { batch = try .thumbnailTask.take() } into loadErrorOutcome
            let loadError = loadErrorOutcome.value()
            if loadError == null
            {
                // A batch drawn before the pages were turned is drawn again.
                if batch.rotation == .pdfView.rotation
                {
                    .installThumbnails(ref batch)
                }
                else
                {
                    .requestThumbnails()
                }
            }

            return
        }

        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        var content: ViewerContent
        .failure = .load.finishDiagnostic(ref content)
        if .failure.kind != .None
        {
            .services.failed(me, ref .failure)
            return
        }

        .passwordState = content.passwordState
        if .passwordState != .None
        {
            if .canAskPassword and .surface
            {
                .showLocked()
                .sendCommandEvent("scope.pdf.unlock")
            }
            else
            {
                .reportLocked()
            }

            return
        }

        .locked?.hide()
        .pdfView.show()
        .pdfView.exchangeDocument(ref content.reader, ref content.page)
        .history.clear()
        .bookmarks  = #move content.outline
        .pageLabels = #move content.labels
        .publishBookmarks()

        .fileIdentity = #move content.fileIdentity
        .facts        = #move content.facts
        .xmp          = #move content.xmp
        .xmpPacket    = #move content.xmpPacket
        .details      = detailsText(ref .facts)
        .applyLayout()
        .refreshNavigation()
        .services.showDetails(me, .details)
        .services.loadingChanged(me)
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind != .Pressed
        {
            evt.accepted = false
            return
        }

        if .handleHistoryKey(evt)
        {
            return
        }

        switch evt.key
        {
        case .Add, .OemPlus where evt.modifiers == .Control:       .sendCommandEvent("scope.pdf.zoomIn")
        case .Subtract, .OemMinus where evt.modifiers == .Control: .sendCommandEvent("scope.pdf.zoomOut")
        case .D0 where evt.modifiers == .Control:                  .sendCommandEvent("scope.viewer.zoomReset")
        case .F where evt.modifiers == .None:                      .sendCommandEvent("scope.pdf.fit")
        case .W where evt.modifiers == .None:                      .sendCommandEvent("scope.pdf.fitWidth")
        case .R where evt.modifiers == .None:                      .sendCommandEvent("scope.pdf.rotateClockwise")
        case .R where evt.modifiers == .Shift:                     .sendCommandEvent("scope.pdf.rotateCounterClockwise")
        case .P where evt.modifiers == (.Control | .Shift):        .sendCommandEvent("scope.pdf.presentation")
        default: evt.accepted = false
        }
    }
}

private impl Panel
{
    internal mtd retire()->bool
    {
        if let dialog = .passwordDialog
        {
            .retiringPassword = true
            discard dialog.closeWithResult(Dialog.BtnCancel)
            return false
        }

        maybeViewerWindowFor(me)?.retirePdfPresentation(me)
        if .pageExportTask.isPending()
        {
            .pageExportTask.cancel()
            if not .pageExportTask.isDone()
            {
                return false
            }

            discard catch .pageExportTask.take()
        }

        if .thumbnailTask.isPending()
        {
            .thumbnailTask.cancel()
            if not .thumbnailTask.isDone()
            {
                return false
            }

            discard catch .thumbnailTask.take()
        }

        if not .load.retire()
        {
            return false
        }

        .clearPassword()
        return true
    }

    mtd clearPassword()
    {
        Crypto.secureClear(.password.toSlice())
        .password.clear()
    }

    mtd startLoad(password: [..] const u8 = [])
    {
        .clearPassword()
        .password.add(password)
        .unlockButton?.enable(false)
        .loadingProgress.publish(.Opening)
        .load.start(func|view = me|()->ViewerContent fail
        {
            defer view.clearPassword()
            return try loadViewerContent(view.fileName.toString(), ref view.loadingProgress, view.password.toSlice())
        },
                    me)
    }

    mtd reportLocked()
    {
        .services.failed(me, texts().ui_PasswordRequired)
    }

    // Cancel leaves the same viewer in place, with a way to ask again without reopening the file.
    mtd showLocked()
    {
        if not .locked
        {
            let stack = StackLayoutCtrl.create(me, .VerticalCenter)
            stack.dockStyle = .Center
            stack.spacing   = .themeMetrics().dialog_BtnPadding * 2
            .locked         = stack
            with .lockedLabel = Label.create(stack, texts().ui_PasswordRequired, {}, null, .WordWrap)
            {
                .layoutSpec.policyX = .Expand
                .setTextAlignment(.Center, .Center)
            }

            let row = StackLayoutCtrl.create(stack, .HorizontalCenter)
            row.layoutSpec.policyX = .Expand
            with .unlockButton = PushButton.create(row, texts().ui_UnlockPdf, {}, "scope.pdf.unlock", .Default)
            {
                .fitWidthToLabel()
            }
        }

        .pdfView.hide()
        .unlockButton!.enable(true)
        .locked.show()
        .applyLayout()
        .services.loadingChanged(me)
    }

    mtd askPassword()
    {
        let surface = .surface
        if not surface or .passwordState == .None or .passwordDialog or .load.isPending()
        {
            return
        }

        let strings = texts()
        let help    = .passwordState == .Rejected ? strings.ui_PasswordRejected : strings.ui_PasswordRequired
        let dialog  = FormDlg.create(surface, {title: strings.ui_UnlockPdf, confirmButtonText: strings.ui_Unlock})
        let field   = dialog.form.addPasswordField(strings.ui_Password, help: help, flags: .None)
        .passwordDialog = dialog
        defer
        {
            field.clear(notify: false)
            .passwordDialog = null
        }

        dialog.validateResult = func|field|(_, result)->bool => result != Dialog.BtnOk or not field.isEmpty()
        let accepted = dialog.doModal() == Dialog.BtnOk
        if .retiringPassword
        {
            return
        }

        if accepted
        {
            .startLoad(field.bytes())
            .services.loadingChanged(me)
        }
    }

    // Appends the matches of the pages whose text the view has extracted so far, and reports
    // whether the whole document has been searched.
    mtd collectMatches(text: string, options: Viewer.SearchOptions, progress: *u64, result: *Array!{Viewer.SearchMatch})->bool
    {
        with var pdfOptions: PdfTextSearchOptions
        {
            .comparison        = options.matchCase ? .Latin1 : .Latin1NoCase
            .wholeWord         = options.wholeWord
            .regularExpression = options.regularExpression
        }

        var matches: Array!{PdfTextMatch}
        let complete = .pdfView.collectTextMatches(text, pdfOptions, progress, ref matches)
        for match in matches
        {
            result.add(Viewer.SearchMatch{match.pageIndex, 0, match.byteOffset, match.byteLength})
        }

        return complete
    }

    mtd revealMatch(match: Viewer.SearchMatch, _: string)->bool
    {
        let departure = .pdfView.readingPosition()
        let revealed  = .pdfView.revealTextMatch(PdfTextMatch{match.major, match.offset, match.length})
        if revealed and departure.isValid() and departure.pageIndex != match.major
        {
            .history.visit(departure)
        }

        return revealed
    }

    // Says which pages carry text: every one, none, or how many are pictures without it, then how
    // many could not be read.
    mtd textLayerText(pictures, unreadable: u64)->String
    {
        let pages = .pdfView.pageCount()
        var result: String
        if pictures == pages
        {
            result = String.from(texts().ui_TextLayerNone)
        }
        else if pictures
        {
            result = Format.toString(texts().ui_TextLayerSome, pictures, pages)
        }
        else if not unreadable
        {
            result = String.from(texts().ui_TextLayerAll)
        }

        if unreadable
        {
            if not result.isEmpty()
            {
                result += " · "
            }

            if unreadable == 1
            {
                result += texts().ui_TextLayerOneUnreadable
            }
            else
            {
                result += Format.toString(texts().ui_TextLayerUnreadable, unreadable)
            }
        }

        return result
    }

    // Says why a complete search found nothing when pages hold no searchable words: pictures of
    // pages without a text layer, which reading cannot tell from text, and pages whose text could
    // not be read. A document whose every page has text leaves the plain answer.
    mtd explainSearch()->String
    {
        var result: String
        let coverage = .pdfView.textCoverage()
        if not coverage.complete
        {
            return result
        }

        let pages = .pdfView.pageCount()
        if coverage.pictures == pages
        {
            result = texts().ui_NoTextLayer
        }
        else if coverage.pictures == 1
        {
            result = Format.toString(texts().ui_OneNoText, pages)
        }
        else if coverage.pictures
        {
            result = Format.toString(texts().ui_SomeNoText, coverage.pictures, pages)
        }

        if coverage.unreadable
        {
            if not result.isEmpty()
            {
                result += " · "
            }

            if coverage.unreadable == 1
            {
                result += texts().ui_OneUnreadable
            }
            else
            {
                result += Format.toString(texts().ui_Unreadable, coverage.unreadable)
            }
        }

        return result
    }

    mtd searchBounds(match: Viewer.SearchMatch, result: *Math.Rectangle)->bool => .pdfView.textMatchRect(PdfTextMatch{match.major, match.offset, match.length}, result)

    mtd refreshNavigation()
    {
        let stepsChanged   = .steps.updateSteps(.pdfView.pageIndex, .pdfView.pageCount())
        let readingChanged = .steps.setCounterText(.pageReadout())
        if stepsChanged or readingChanged
        {
            .services.chromeChanged(me)
        }

        .exportPageButton.enable(.pdfView.pageCount() > 0 and not .pageExporting)
        .navigation.pageCount   = .pdfView.pageCount()
        .navigation.currentPage = .pdfView.pageIndex
        if .gallery != null and .thumbnailScroll.isVisible()
        {
            .gallery.revealCurrentPage()
        }
    }

    // Returns the size the pages are shown at, in percent of the size they would print at, as the
    // zoom readout shows it. A page's 100 % is its actual size, as a picture's is its own pixels.
    internal mtd zoomPercent()->u32 => cast(u32, Math.round(.pdfView.effectiveZoom() / PdfView.ActualSizeZoom * 100))

    mtd refreshZoom()
    {
        .zoomLabel.setText(Viewer.zoomText(.zoomPercent()))
    }

    // Reports whether the layout pairs pages, so that a cover has a place to stand alone in.
    mtd showsPairs()->bool => .pdfView.pageLayout == .Facing or .pdfView.pageLayout == .ContinuousFacing

    // Turns the pages, and their thumbnails with them. The file keeps its own rotation.
    internal mtd setRotation(quarterTurns: u32)
    {
        let previous = .pdfView.rotation
        .pdfView.setRotation(quarterTurns)
        if .pdfView.rotation == previous
        {
            return
        }

        .clearThumbnails()
        .requestThumbnails()
        .gallery.invalidate()
        .services.informationChanged(me)
    }

    // Shows the pages at `percent` of their actual size.
    internal mtd setZoomPercent(percent: u32)
    {
        .pdfView.setZoom(PdfView.ActualSizeZoom * cast(f32, percent) / 100)
    }

    // Returns the label the document gives page `index`, or an empty string when it is only its
    // position: no labels, or a label that is the page number itself.
    internal mtd pageLabelOf(index: u64)->string
    {
        if index >= .pageLabels.count
        {
            return ""
        }

        let label = .pageLabels[index].toString()
        return label == Format.toString("%", index + 1).toString() ? "" : label
    }

    // Returns the page reading: the position among the pages, after the page's own label when the
    // document gives one and it fits the reading, as `p. iv (4/120)`.
    internal mtd pageReadout()->String
    {
        const LabelledLimit = 13_u64
        let position = Format.toString("%/%", Math.min(.pdfView.pageIndex + 1, .pdfView.pageCount()), .pdfView.pageCount())
        let label    = .pageLabelOf(.pdfView.pageIndex)
        if label.count and label.count + position.length + 3 <= LabelledLimit
        {
            return Format.toString(appStrings().ui_LabelledPageReading, label, position)
        }

        return Viewer.pageReading(.Page, .pdfView.pageIndex, .pdfView.pageCount())
    }

    // Returns the page in view, in surface coordinates: the margins beside it turn the pages.
    internal mtd pageBounds()->Math.Rectangle
    {
        let column = .pdfView.pageColumn()
        let view   = .pdfView.surfaceRect()
        return {view.x + column.x, view.y, column.width, view.height}
    }

    // Lists the bookmarks in the outline, each addressed by its index, so the outline can filter
    // them and find them again.
    mtd publishBookmarks()
    {
        if not .outline
        {
            return
        }

        var headings: Array!{DocumentHeading}
        for entry, index in .bookmarks
        {
            headings.add(DocumentHeading{entry.title, entry.level, index})
        }

        .outline.publish(headings.toSlice())
        .setNavigationMode(.bookmarks.isEmpty())
    }

    // Marks in the outline the bookmark being read: the last one at or before the point standing
    // at the top of the view. At the end of the document a later bookmark cannot rise to the top,
    // so one the reader chose there stays marked.
    internal mtd followReading()
        where ends any ListCtrl
    {
        if not .outline
        {
            return
        }

        let place = .pdfView.readingPosition()
        if not place.isValid()
        {
            return
        }

        // A bookmark's point is brought to the top of the view within a rounding of the scroll.
        const Slack = 1.0
        var reading = Swag.U64.Max
        for entry, index in .bookmarks where entry.pageIndex < place.pageIndex or
                                             (entry.pageIndex == place.pageIndex and entry.position.y <= place.point.y + Slack)
        {
            reading = index
        }

        if reading == Swag.U64.Max
        {
            return
        }

        .outline.markReading(reading, atEnd: .pdfView.readingProgress() >= 1)
    }

    // Shows the place a bookmark names, remembering the one the reader leaves. A bookmark that
    // only groups others, or whose destination the document does not resolve, moves nothing.
    internal mtd showBookmark(index: u64)
        where ends .history.backVisits
    {
        if index >= .bookmarks.count
        {
            return
        }

        let entry = ref .bookmarks[index]
        .showPagePosition(entry.pageIndex, entry.position)
    }

    mtd showPagePosition(index: u64, point: Math.Point)
    {
        if index >= .pdfView.pageCount()
        {
            return
        }

        .history.visit(.pdfView.readingPosition())
        .pdfView.showPosition(index, point)
    }

    // Returns to the place the last jump left, at the zoom it was read at.
    internal mtd goBack()
        where ends .history.forwardVisits
    {
        if .history.canGoBack()
        {
            discard .pdfView.restoreReadingPosition(.history.back(.pdfView.readingPosition()))
        }
    }

    // Undoes the last return.
    internal mtd goForward()
        where ends .history.backVisits
    {
        if .history.canGoForward()
        {
            discard .pdfView.restoreReadingPosition(.history.forward(.pdfView.readingPosition()))
        }
    }

    mtd handleHistoryKey(evt: *const KeyEvent)->bool
    {
        // Without a place of its own left, the key returns to the document a link came from.
        let direction = Viewer.historyKeyDirection(evt)
        if not direction or not .history.canGo(direction)
        {
            return false
        }

        .sendCommandEvent(direction < 0 ? "scope.pdf.back" : "scope.pdf.forward")
        return true
    }

    // Gives the lens the pages and the zoom of the document.
    internal mtd describeLens(entries: *Viewer.LensEntries)
    {
        const levels = [50, 100, 125, 150, 200]
        const ids    = ["scope.pdf.zoom50", "scope.pdf.zoomActual", "scope.pdf.zoom125", "scope.pdf.zoom150", "scope.pdf.zoom200"]
        for level, index in levels
        {
            entries.add(Viewer.zoomText(cast(u32, level)),
                        .ZoomLevels,
                        func|view = me, level|() { view.setZoomPercent(cast(u32, level)) },
                        checked: .pdfView.pageCount() != 0 and .zoomPercent() == level,
                        disabled: .pdfView.pageCount() == 0,
                        bindId: ids[index])
        }

        .steps.addPageJump(entries)

        // `:` and a page, by its position or its label, go to that page.
        if entries.prefix == .Line
        {
            let index = .typedPageIndex(entries.query.toString())
            if index == Swag.U64.Max
            {
                return
            }

            let label = .pageLabelOf(index)
            let named = label.count ? Format.toString("% (%)", label, index + 1) : Format.toString("%", index + 1)
            let entry = entries.addOptionInvocation("scope.pdf.goToPage", "page", entries.query, Format.toString(appStrings().lens_GoToPage, named), .GoTo)

            // The row leads with the page's position, as the other numbered jump rows do: a label
            // with its position would not fit the narrow column before the title.
            if entry
            {
                entry.lead = Format.toString("%", index + 1)
            }

            return
        }

        let strings = texts()
        if .passwordState != .None and .canAskPassword
        {
            entries.add(strings.ui_UnlockPdf, .File, func|view = me|() { view.askPassword() }, bindId: "scope.pdf.unlock")
        }

        .steps.addPageTurn(entries, -1, strings.ui_Previous, {.Control, .PageUp})
        .steps.addPageTurn(entries, 1, strings.ui_Next, {.Control, .PageDown})
        entries.add(strings.ui_ShowPages, .Grid, func|view = me|() { view.openPages() }, disabled: not .pdfView.pageCount(), bindId: "scope.pdf.thumbnails")
        entries.add(strings.ui_ExportPageShort, .Export, func|view = me|() { view.showExportMenu() }, disabled: not .pdfView.pageCount() or .pageExporting, bindId: "scope.pdf.exportMenu")
        let pageExportUnavailable = not .pdfView.pageCount() or .pageExporting
        entries.addArgumentCommand(ExportPageCommand,
                                   strings.ui_ExportPage,
                                   .SaveAs,
                                   func|view = me|(args) { view.runExport(false, args) },
                                   disabled: pageExportUnavailable,
                                   argumentHelp: "Use path: with the PNG destination. Optional page: is a one-based page number, and optional dpi: goes from 36 to 1200.",
                                   argumentType: ExportOptions)
        entries.addArgumentCommand(ExportRangeCommand,
                                   strings.ui_ExportRange,
                                   .Export,
                                   func|view = me|(args) { view.runExport(true, args) },
                                   disabled: pageExportUnavailable,
                                   argumentHelp: "Use path: with the destination folder, and range: such as 1-3. Optional dpi: goes from 36 to 1200.",
                                   argumentType: ExportOptions)
        entries.addArgumentCommand(ExportMetadataCommand,
                                   strings.ui_ExportXmpPacket,
                                   .Export,
                                   func|view = me|(args) { view.runExportMetadata(args) },
                                   disabled: .xmpPacket.isEmpty(),
                                   argumentHelp: "Use path: with the destination XMP file.",
                                   argumentType: ExportMetadataOptions)

        // The inventory is read when the sheet first asks, so the command stays offered until then.
        let noAttachments = not .pdfView.pageCount() or (.componentsRead and .components.attachments.isEmpty())
        entries.addArgumentCommand(ExtractAttachmentsCommand,
                                   strings.ui_ExtractAttachments,
                                   .Export,
                                   func|view = me|(args) { view.runExtract(false, args) },
                                   disabled: noAttachments,
                                   argumentHelp: "Use path: with the destination folder; every embedded file is saved there under its own name.",
                                   argumentType: ExtractOptions)
        entries.addArgumentCommand(ExtractImagesCommand,
                                   strings.ui_ExtractImages,
                                   .Export,
                                   func|view = me|(args) { view.runExtract(true, args) },
                                   disabled: not .pdfView.pageCount(),
                                   argumentHelp: "Use path: with the destination folder; the JPEG and JPEG 2000 images of the current page are saved there as stored.",
                                   argumentType: ExtractOptions)
        entries.add(strings.ui_Back, .ChevronLeft, func|view = me|() { view.goBack() }, disabled: not .history.canGoBack(), defaultKey: {modifiers: .Alt, key: .Left}, bindId: "scope.pdf.back", listed: false)
        entries.add(strings.ui_Forward, .ChevronRight, func|view = me|() { view.goForward() }, disabled: not .history.canGoForward(), defaultKey: {modifiers: .Alt, key: .Right}, bindId: "scope.pdf.forward", listed: false)

        // The page view zooms by factors, far past the shared bounds, so only actual size, the
        // 100 % of the readout, is the shared row; it reads as chosen while the pages show at it.
        // The steps read as unavailable at the page view's own limits.
        entries.add(appStrings().cmd_ZoomIn, .ZoomIn, func|view = me|() { view.pdfView.zoomIn() }, disabled: not .pdfView.canZoomIn(), defaultKey: {modifiers: .Control, key: .OemPlus}, bindId: "scope.pdf.zoomIn")
        entries.add(appStrings().cmd_ZoomOut, .ZoomOut, func|view = me|() { view.pdfView.zoomOut() }, disabled: not .pdfView.canZoomOut(), defaultKey: {modifiers: .Control, key: .OemMinus}, bindId: "scope.pdf.zoomOut")
        entries.addZoom(.Reset, .zoomPercent(), func|view = me|() { view.pdfView.actualSize() })
        entries.add(strings.ui_Fit, .FitView, func|view = me|() { view.pdfView.zoomToFit() }, checked: .pdfView.zoomMode == .FitPage, defaultKey: {modifiers: .None, key: .F}, bindId: "scope.pdf.fit")
        entries.add(strings.ui_FitWidth, .FitWidth, func|view = me|() { view.pdfView.zoomToFitWidth() }, checked: .pdfView.zoomMode == .FitWidth, defaultKey: {modifiers: .None, key: .W}, bindId: "scope.pdf.fitWidth")
        entries.add(strings.ui_Continuous, .Outline, func|view = me|() { view.pdfView.setPageLayout(.Continuous) }, checked: .pdfView.pageLayout == .Continuous, bindId: "scope.pdf.layoutContinuous")
        entries.add(strings.ui_SinglePage, .File, func|view = me|() { view.pdfView.setPageLayout(.Single) }, checked: .pdfView.pageLayout == .Single, bindId: "scope.pdf.layoutSingle")
        entries.add(strings.ui_Facing, .Columns, func|view = me|() { view.pdfView.setPageLayout(.Facing) }, checked: .pdfView.pageLayout == .Facing, bindId: "scope.pdf.layoutFacing")
        entries.add(strings.ui_ContinuousFacing, .Columns, func|view = me|() { view.pdfView.setPageLayout(.ContinuousFacing) }, checked: .pdfView.pageLayout == .ContinuousFacing, bindId: "scope.pdf.layoutContinuousFacing")
        entries.add(strings.ui_CoverPage,
                    .File,
                    func|view = me|() { view.pdfView.setCoverPage(not view.pdfView.coverPage) },
                    disabled: not .showsPairs(),
                    checked: .pdfView.coverPage,
                    bindId: "scope.pdf.coverPage")
        entries.add(strings.ui_RotateClockwise,
                    .Redo,
                    func|view = me|() { view.setRotation(view.pdfView.rotation + 1) },
                    disabled: not .pdfView.pageCount(),
                    defaultKey: {modifiers: .None, key: .R},
                    bindId: "scope.pdf.rotateClockwise")
        entries.add(strings.ui_RotateCounterClockwise,
                    .Undo,
                    func|view = me|() { view.setRotation(view.pdfView.rotation + 3) },
                    disabled: not .pdfView.pageCount(),
                    defaultKey: {modifiers: .Shift, key: .R},
                    bindId: "scope.pdf.rotateCounterClockwise")
        if let window = maybeViewerWindowFor(me)
        {
            let presenting = window.presentsPdf(me)
            entries.add(presenting ? strings.ui_LeavePresentation : strings.ui_Presentation,
                        presenting ? .ExitFullScreen : .FullScreen,
                        func|view = me|() { discard (maybeViewerWindowFor(view)?.togglePdfPresentation(view) orelse false) },
                        disabled: not presenting and (not .pdfView.pageCount() or not window.canPresentPdf(me)),
                        defaultKey: {modifiers: .Control | .Shift, key: .P},
                        bindId: "scope.pdf.presentation")
        }

        entries.add(appStrings().cmd_ZoomMenu, .ZoomLevels, func|view = me|() { view.showZoomMenu() }, bindId: "scope.pdf.zoomMenu")

        // The commands of the page's context menu, so none of them needs a right click.
        entries.add(strings.ui_CopyText, .Copy, func|view = me|() { discard view.pdfView.copySelection() }, disabled: not .pdfView.hasSelection(), defaultKey: {modifiers: .Control, key: .C}, bindId: "scope.pdf.copyText")
        entries.add(strings.ui_SelectPage, .SelectAll, func|view = me|() { view.pdfView.selectAll() }, disabled: not .pdfView.pageCount(), defaultKey: {modifiers: .Control, key: .A}, bindId: "scope.pdf.selectPage")
        entries.add(Gui.strings().pdf_CopyRegionImage,
                    .Copy,
                    func|view = me|() { view.pdfView.beginRegionCopy() },
                    disabled: not .pdfView.pageCount(),
                    bindId: "scope.pdf.copyRegionImage")
    }

    mtd runExport(rangeExport: bool, arguments: [..] const string)
    {
        let pages = .pdfView.pageCount()
        if not pages or .pageExporting
        {
            return
        }

        if not arguments.count
        {
            if rangeExport
            {
                .promptExportRange()
            }
            else
            {
                .promptExportPage()
            }

            return
        }

        var options: ExportOptions
        let parsed = catch Commands.parse(ref options, arguments) { return; }
        if options.path.isEmpty() or options.dpi < 36 or options.dpi > 1200
        {
            return
        }

        if rangeExport
        {
            var range: PageRange
            if not parsed.isSet(ref options.page) and parsePageRange(options.range, pages, ref range)
            {
                let stem = Path.fileNameWithoutExtension(.fileName) orelse .fileName.toString()
                .startPageRangeExport(range, options.path, stem, options.dpi)
            }
        }
        else if not parsed.isSet(ref options.range) and (not parsed.isSet(ref options.page) or (options.page and options.page <= pages))
        {
            let page = parsed.isSet(ref options.page) ? options.page - 1 : .pdfView.pageIndex
            .startPageExport(page, options.path, options.dpi)
        }
    }

    mtd runExportMetadata(arguments: [..] const string)
    {
        if .xmpPacket.isEmpty()
        {
            return
        }

        if not arguments.count
        {
            .promptExportXmpPacket()
            return
        }

        var options: ExportMetadataOptions
        discard catch Commands.parse(ref options, arguments) { return; }
        if not options.path.isEmpty()
        {
            var failure: Swag.Error
            catch { try .exportXmpPacket(options.path) } into failure
            if failure.value()
            {
                .showExportNotice(texts().ui_ExportXmpFailed, .Failure)
                return
            }

            .showExportNotice(texts().ui_ExportXmpSaved, .Done)
        }
    }

    mtd promptExportPage()
    {
        let surface = .surface
        if not surface or not .pdfView.pageCount() or .pageExporting
        {
            return
        }

        let pageIndex = .pdfView.pageIndex
        let dpi       = .chooseExportDpi()
        if not dpi
        {
            return
        }

        let stem = Path.fileNameWithoutExtension(.fileName) orelse .fileName.toString()
        let suggestedName = Format.toString("%-page-%-%.png", stem, pageIndex + 1, dpi)
        var options: FileDlgOptions
        options.mode          = .CreateFile
        options.title         = texts().ui_ExportPage
        options.initialFolder = Path.directoryName(.fileName) orelse ""
        options.initialName   = suggestedName.toString()
        options.filters.add({texts().ui_ExportPageType, ".png"})
        let dialog = FileDlg.create(surface, options)
        if dialog.doModal() == Dialog.BtnOk
        {
            .sendCommand!{ExportOptions}(ExportPageCommand, {path: dialog.selectedPath(), page: pageIndex + 1, dpi: dpi})
        }
    }

    mtd promptExportRange()
    {
        let surface = .surface
        if not surface or not .pdfView.pageCount() or .pageExporting
        {
            return
        }

        let defaultRange = Format.toString("1-%", .pdfView.pageCount())
        var options: EditDlgOptions
        options.title   = texts().ui_ExportRangeTitle
        options.message = texts().ui_ExportRangePrompt
        options.text    = defaultRange.toString()
        let dialog = EditDlg.createSingleLine(surface, options)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        var range: PageRange
        if not parsePageRange(dialog.text(), .pdfView.pageCount(), ref range)
        {
            .showExportNotice(texts().ui_InvalidExportRange, .Failure)
            return
        }

        let dpi = .chooseExportDpi()
        if not dpi
        {
            return
        }

        var folderOptions: FileDlgOptions
        folderOptions.mode          = .SelectFolder
        folderOptions.title         = texts().ui_SelectExportFolder
        folderOptions.initialFolder = Path.directoryName(.fileName) orelse ""
        let folderDialog = FileDlg.create(surface, folderOptions)
        if folderDialog.doModal() != Dialog.BtnOk
        {
            return
        }

        let selected = Format.toString("range: %-%", range.first + 1, range.last + 1)
        .sendCommand!{ExportOptions}(ExportRangeCommand, {path: folderDialog.selectedPath(), range: selected, dpi: dpi})
    }

    internal mtd runExtract(images: bool, arguments: [..] const string)
    {
        if not .pdfView.pageCount()
        {
            return
        }

        if not arguments.count
        {
            .promptExtract(images)
            return
        }

        var options: ExtractOptions
        discard catch Commands.parse(ref options, arguments) { return; }
        if options.path.isEmpty()
        {
            return
        }

        var failure: Swag.Error
        var count:   u64
        let stem = Path.fileNameWithoutExtension(.fileName) orelse .fileName.toString()
        catch
        {
            if images
            {
                count = try saveImages(.pdfView, .pdfView.pageIndex, stem, options.path.toString())
            }
            else
            {
                count = try saveAttachments(.pdfView, .documentComponents(), options.path.toString())
            }
        } into failure
        if failure.value() != null
        {
            .showExportNotice(texts().ui_ExtractFailed, .Failure)
        }
        else if count == 0
        {
            .showExportNotice(texts().ui_ExtractNone, .None)
        }
        else
        {
            .showExportNotice(Format.toString(texts().ui_ExtractSaved, count).toString(), .Done)
        }
    }

    mtd promptExtract(images: bool)
    {
        let surface = .surface
        if not surface
        {
            return
        }

        var folderOptions: FileDlgOptions
        folderOptions.mode          = .SelectFolder
        folderOptions.title         = texts().ui_SelectExtractFolder
        folderOptions.initialFolder = Path.directoryName(.fileName) orelse ""
        let folderDialog = FileDlg.create(surface, folderOptions)
        if folderDialog.doModal() == Dialog.BtnOk
        {
            .sendCommand!{ExtractOptions}(images ? ExtractImagesCommand : ExtractAttachmentsCommand, {path: folderDialog.selectedPath()})
        }
    }

    mtd promptExportXmpPacket()
    {
        let surface = .surface
        if not surface or .xmpPacket.isEmpty()
        {
            return
        }

        let labels = texts()
        let name   = Format.toString("%.xmp", Path.fileNameWithoutExtension(.fileName) orelse "metadata")
        with var options: FileDlgOptions
        {
            .mode          = .CreateFile
            .title         = labels.ui_ExportXmpPacket
            .initialFolder = Path.directoryName(me.fileName) orelse ""
            .initialName   = name.toString()
            .filters.add({labels.ui_XmpFileType, ".xmp"})
        }

        let dialog = FileDlg.create(surface, options)
        if dialog.doModal() == Dialog.BtnOk
        {
            .sendCommand!{ExportMetadataOptions}(ExportMetadataCommand, {path: dialog.selectedPath()})
        }
    }

    // Saves the opaque packet from the open document independently of its descriptive readings.
    internal mtd exportXmpPacket(target: string) fail
    {
        if .xmpPacket.isEmpty()
        {
            fail Errors.BadParameterError{texts().ui_ExportXmpFailed}
        }

        let bytes = .xmpPacket.toSlice()
        try writePdfExport(target, ref bytes)
    }

    mtd chooseExportDpi()->u32
    {
        let menu = MenuCtrl.createPopup(me, owner: me)
        menu.addItem(texts().ui_ExportDpi150, "150", .theme().icon(.SaveAs, themeRowIconSize(.themeMetrics())))
        menu.addItem(texts().ui_ExportDpi300, "300", .theme().icon(.SaveAs, themeRowIconSize(.themeMetrics())), checked: true)
        menu.addItem(texts().ui_ExportDpi600, "600", .theme().icon(.SaveAs, themeRowIconSize(.themeMetrics())))
        switch menu.doModal(.exportPageButton, autoDestroy: true, dispatchCommand: false) orelse ""
        {
        case "150": return 150
        case "300": return 300
        case "600": return 600
        }

        return 0
    }

    mtd showExportMenu()
    {
        if .pageExporting
        {
            return
        }

        let menu = MenuCtrl.createPopup(me, owner: me)
        menu.addItem(texts().ui_ExportPage, ExportPageCommand, .theme().icon(.SaveAs, themeRowIconSize(.themeMetrics())))
        menu.addItem(texts().ui_ExportRange, ExportRangeCommand, .theme().icon(.Export, themeRowIconSize(.themeMetrics())))
        discard menu.doModal(.exportPageButton, autoDestroy: true)
    }

    mtd showExportNotice(message: string, tone: ToastTone)
    {
        if not .pageExportToast
        {
            .pageExportToast = Toast.create(me)
        }

        .pageExportToast.show(message, "", tone)
    }

    internal mtd startPageExport(index: u64, target: string, dpi: u32 = PageExportDpi)
    {
        if .pageExporting or index >= .pdfView.pageCount()
        {
            return
        }

        .pageExporting   = true
        .pageExportRange = false
        .pageExportPath  = String.from(target)
        .pageExportDpi   = dpi
        .exportPageButton.enable(false)
        .pageExportTask.submit(func|view = me, index|()->String fail
        {
            var reader = #move try view.pdfView.forkReader()
            let image  = try renderPageAtDpi(ref reader, index, view.pageExportDpi)
            try writePageImage(ref image, view.pageExportPath)
            return view.pageExportPath
        },
                               me.taskNotifier(ref .pageExportTask))
    }

    internal mtd startPageRangeExport(range: PageRange, folder, stem: string, dpi: u32)
    {
        if .pageExporting or
           range.first > range.last or
           range.last >= .pdfView.pageCount() or
           range.last - range.first + 1 > MaxExportPages
        {
            return
        }

        .pageExporting    = true
        .pageExportRange  = true
        .pageExportFolder = String.from(folder)
        .pageExportStem   = String.from(stem)
        .pageExportFirst  = range.first
        .pageExportLast   = range.last
        .pageExportDpi    = dpi
        .exportPageButton.enable(false)
        .pageExportTask.submit(func|view = me|()->String fail
        {
            var reader = #move try view.pdfView.forkReader()
            return try savePageRange(ref reader, view.pageExportFolder, view.pageExportStem, view.pageExportFirst, view.pageExportLast, view.pageExportDpi)
        },
                               me.taskNotifier(ref .pageExportTask))
    }

    internal mtd finishPageExport()
    {
        if not .pageExporting or not .pageExportTask.isDone()
        {
            return
        }

        .pageExporting = false
        var saved:       String
        var exportError: Swag.Error
        catch { saved = try .pageExportTask.take() } into exportError
        let failure = exportError.value()
        if failure != null
        {
            if not Swag.isCancelled()
            {
                if not .pageExportToast
                {
                    .pageExportToast = Toast.create(me)
                }

                .pageExportToast.show(texts().ui_ExportPageFailed, Viewer.failureText(failure), .Failure)
            }
        }
        else
        {
            if not .pageExportToast
            {
                .pageExportToast = Toast.create(me)
            }

            if .pageExportRange
            {
                .pageExportToast.show(texts().ui_ExportRangeSaved, saved, .Done)
            }
            else
            {
                .pageExportToast.show(texts().ui_ExportPageSaved, Path.fileName(saved) orelse saved.toString(), .Done)
            }
        }

        .pageExportRange = false
        .refreshNavigation()
    }

    // Offers the zoom presets, fit to page or width, and the continuous or single-page layout, with
    // the level in use, the fit and the layout checked. A page is read near its actual size, so the
    // levels stay around 100 % as the text viewers' do rather than reaching down as a picture's do.
    mtd showZoomMenu()
    {
        let menu    = MenuCtrl.createPopup(me, owner: me)
        let percent = .zoomPercent()
        menu.onPrepareItem = func(_, item)
        {
            if Utf8.startsWith(item.id orelse "", "scope.pdf.zoom")
            {
                item.icon = {}
            }
        }

        menu.addItem("50 %", "scope.pdf.zoom50", checked: percent == 50)
        menu.addItem("100 %", "scope.pdf.zoomActual", checked: percent == 100)
        menu.addItem("125 %", "scope.pdf.zoom125", checked: percent == 125)
        menu.addItem("150 %", "scope.pdf.zoom150", checked: percent == 150)
        menu.addItem("200 %", "scope.pdf.zoom200", checked: percent == 200)
        menu.addSeparator()
        menu.addItem(texts().ui_Fit,
                     "scope.pdf.fit",
                     .theme().icon(.FitView, themeRowIconSize(.themeMetrics())),
                     shortcut: .keyShortcutName("scope.pdf.fit", "F"),
                     checked: .pdfView.zoomMode == .FitPage)
        menu.addItem(texts().ui_FitWidth,
                     "scope.pdf.fitWidth",
                     .theme().icon(.FitWidth, themeRowIconSize(.themeMetrics())),
                     shortcut: .keyShortcutName("scope.pdf.fitWidth", "W"),
                     checked: .pdfView.zoomMode == .FitWidth)
        menu.addSeparator()
        menu.addItem(texts().ui_Continuous, "scope.pdf.layoutContinuous", .theme().icon(.Outline, themeRowIconSize(.themeMetrics())), checked: .pdfView.pageLayout == .Continuous)
        menu.addItem(texts().ui_SinglePage, "scope.pdf.layoutSingle", .theme().icon(.File, themeRowIconSize(.themeMetrics())), checked: .pdfView.pageLayout == .Single)
        menu.addItem(texts().ui_Facing, "scope.pdf.layoutFacing", .theme().icon(.Columns, themeRowIconSize(.themeMetrics())), checked: .pdfView.pageLayout == .Facing)
        menu.addItem(texts().ui_ContinuousFacing, "scope.pdf.layoutContinuousFacing", .theme().icon(.Columns, themeRowIconSize(.themeMetrics())), checked: .pdfView.pageLayout == .ContinuousFacing)
        menu.addItem(texts().ui_CoverPage, "scope.pdf.coverPage", disabled: not .showsPairs(), checked: .pdfView.coverPage)
        menu.addSeparator()
        menu.addItem(texts().ui_RotateClockwise,
                     "scope.pdf.rotateClockwise",
                     .theme().icon(.Redo, themeRowIconSize(.themeMetrics())),
                     shortcut: .keyShortcutName("scope.pdf.rotateClockwise", "R"))
        menu.addItem(texts().ui_RotateCounterClockwise,
                     "scope.pdf.rotateCounterClockwise",
                     .theme().icon(.Undo, themeRowIconSize(.themeMetrics())),
                     shortcut: .keyShortcutName("scope.pdf.rotateCounterClockwise", "Shift R"))
        discard menu.doModal(.zoomLabel, autoDestroy: true)
    }

    // Creates the page view of `fileName`, with pagination in `commands` and zoom in `info`, and starts
    // opening the document in the background.
    func create(contentParent, info, commands: *Wnd, fileName: string, services: Viewer.HostServices = {}, canAskPassword = false)->*Panel
    {
        with let result = Wnd.create!{Panel}(contentParent, "scope.pdf")
        {
            .backgroundStyle = .View
            .services        = services
            .info            = info
            .commands        = commands
            .fileName        = String.from(fileName)
            .canAskPassword  = canAskPassword
        }

        result.createPageControls()
        result.createZoomControl()
        result.createPageView()
        result.edges.attach(result, ref result.steps, func|view = result|()->Math.Rectangle => view.pageBounds())
        result.hookOnChildEvent = func|view = result|(_, evt)->bool
        {
            if view.edges.claim(evt)
            {
                return true
            }

            if evt is KeyEvent as key
            {
                if view.handleHistoryKey(key)
                {
                    return true
                }

                let direction = Viewer.pageKeyDirection(key)
                view.steps.turn(direction)
                return direction != 0
            }

            return false
        }

        result.applyLayout()
        result.refreshZoom()
        result.startLoad()
        return result
    }

    // Creates the previous-page and next-page arrows in the transport, and the page reading at the
    // start of the information group.
    mtd createPageControls()
    {
        let turn = func|view = me|(dir: s32)
        {
            if dir < 0
            {
                view.pdfView.previousPage()
            }
            else
            {
                view.pdfView.nextPage()
            }
        }

        .steps.bindCommands(me, "scope.pdf.previous", "scope.pdf.next", "scope.pdf.goToPage")
        .pageLabel = .steps.createReading(.commands, .info, "scope.pdf.page", .Page, turn, func|view = me|(index)
        {
            view.history.visit(view.pdfView.readingPosition())
            view.pdfView.showPage(index)
        })
        .steps.labelAt = func|view = me|(index)->string
        {
            return view.pageLabelOf(index)
        }

        .steps.resolveLabel = func|view = me|(typed)->u64
        {
            for label, index in view.pageLabels where not label.isEmpty() and Utf8.compare(label.toString(), typed, .Latin1NoCase) == 0
            {
                return index
            }

            return Swag.U64.Max
        }

        with .exportPageButton = Viewer.createReadingButton(.info, .SaveAs)
        {
            .dockStyle = .Left
            .toolTip   = texts().ui_ExportPageShort
            .enable(false)
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.pdf.exportMenu") }
        }
    }

    // Creates the zoom menu button at the end of the information group.
    mtd createZoomControl()
    {
        with .zoomLabel = Viewer.createZoomButton(.info, "scope.pdf.zoom", texts().ui_ZoomMenu)
        {
            .dockStyle       = .Right
            .preferredSize.x = Viewer.ZoomButtonWidth
            .sigPressed      += func|view = me|(_) { view.sendCommandEvent("scope.pdf.zoomMenu") }
        }
    }

    // Creates the page view and keeps the controls in step with its page and zoom.
    mtd createPageView()
    {
        with .pdfView = PdfView.create(me)
        {
            .dockStyle      = .Center
            .sigPageChanged += func|view = me|(_)
            {
                view.refreshNavigation()
                view.services.informationChanged(view)
            }

            .sigLocalLinkActivated += func|view = me|(_, index, point)
            {
                view.showPagePosition(index, point)
            }

            // The text layer of every page is known; the information sheet can state it.
            .sigTextExtracted += func|view = me|(_)
            {
                view.services.informationChanged(view)
            }

            .sigZoomChanged += func|view = me|(_)
            {
                view.refreshZoom()
            }

            // Only an open outline follows the reading as it moves; a closed one catches up as it opens.
            .sigScrolled += func|view = me|(_)
            {
                view.outline?.followOpenReading()
            }

            // A page that cannot be drawn leaves the document readable, so the viewer keeps
            // the other pages and states the gap in the information sheet.
            .sigRenderError += func|view = me|(_, _)
            {
                view.services.informationChanged(view)
            }

            .sigPageOmitted += func|view = me|(_, _)
            {
                view.services.informationChanged(view)
                if not view.omissionNoticed
                {
                    view.omissionNoticed = true
                    view.showExportNotice(texts().ui_OmissionNotice, .None)
                }
            }
        }
    }
}

// Creates the integrated PDF view.
impl Panel
{
    // States what the page in view could not show, in terms a reader can act on.
    //
    // The decoder's own messages stay out of the sheet: each reading names the kind of content
    // and whether this viewer lacks support for it or the file is damaged.
    mtd describeOmissions(sheet: *InfoSheet)
        where ends sheet
    {
        let labels = texts()
        let index  = .pdfView.pageIndex
        if .pdfView.isPageUnreadable(index)
        {
            sheet.addSection(labels.ui_OmittedContent)
            sheet.addReading(labels.ui_OmittedPage, labels.ui_PageUnreadable)
            return
        }

        let omissions = .pdfView.pageOmissions(index)
        if omissions.isEmpty()
        {
            return
        }

        sheet.addSection(labels.ui_OmittedContent)
        for omission in omissions
        {
            var label: String
            switch omission.kind
            {
            case .Image:       label = String.from(labels.ui_OmittedImage)
            case .InlineImage: label = String.from(labels.ui_OmittedInlineImage)
            case .Form:        label = String.from(labels.ui_OmittedForm)
            case .Font:        label = String.from(labels.ui_OmittedFont)
            case .Content:     label = String.from(labels.ui_OmittedPageContent)
            case .Annotation:  label = String.from(labels.ui_OmittedAnnotations)
            case .Shading:     label = String.from(labels.ui_OmittedShading)
            case .Pattern:     label = String.from(labels.ui_OmittedPattern)
            case .SoftMask:    label = String.from(labels.ui_OmittedSoftMask)
            case .TextClip:    label = String.from(labels.ui_OmittedTextClip)
            }

            if not omission.name.isEmpty()
            {
                label = Format.toString("% %", label, omission.name)
            }

            sheet.addReading(label, omission.cause == .Unsupported ? labels.ui_OmissionUnsupported : labels.ui_OmissionDamaged)
        }
    }

    // Describes the document in the information sheet: its pages and their size, then its title,
    // author and bookmarks when it records them.
    mtd describeInformation(sheet: *InfoSheet)
    {
        if not .facts.pageCount
        {
            return
        }

        var data: MediaInfoData
        let pages = .facts.pageCount == 1 ? String.from(texts().ui_OnePage) : Format.toString(texts().ui_Pages, .facts.pageCount)
        data.addFigure(.Pages, pages)
        let geometry    = catch .pdfView.currentPageGeometry() orelse {}
        let hasGeometry = geometry.displaySize.x > 0 and geometry.displaySize.y > 0
        let size        = hasGeometry ? geometry.displaySize : .facts.pageSize
        if size.x > 0 and size.y > 0
        {
            data.addFigure(.Dimensions, paperText(size))
        }

        if hasGeometry
        {
            sheet.addSection(texts().ui_PageGeometry)
            sheet.addReading(texts().ui_GeometryPage, .pageReadout())
            let displayedSize = Format.toString("% × % pt", pagePointText(size.x), pagePointText(size.y))
            let media         = pageBoxText(geometry.mediaBox)
            sheet.addReading(texts().ui_DisplayedSize, displayedSize, copyValue: displayedSize)
            sheet.addReading("MediaBox", media, copyValue: media, mono: true)
            if geometry.hasCropBox
            {
                let crop = pageBoxText(geometry.cropBox)
                sheet.addReading("CropBox", crop, copyValue: crop, mono: true)
            }

            addPageBoxReading(sheet, "BleedBox", geometry.bleedBox)
            addPageBoxReading(sheet, "TrimBox", geometry.trimBox)
            addPageBoxReading(sheet, "ArtBox", geometry.artBox)
        }

        .describeOmissions(sheet)

        data.add(.Document, group: true)
        if not .facts.title.isEmpty()
        {
            data.add(.Title, .facts.title)
        }

        if not .facts.author.isEmpty()
        {
            data.add(.Author, .facts.author)
        }

        let metadata = .pdfView.metadata()
        let created  = pdfDateText(metadata.creationDate)
        let saved    = pdfDateText(metadata.modificationDate)
        let labels   = texts()
        let readings = [
            {label: labels.ui_Subject,   value: metadata.subject.toString()},
            {label: labels.ui_Keywords,  value: metadata.keywords.toString()},
            {label: labels.ui_Creator,   value: metadata.creator.toString()},
            {label: labels.ui_Producer,  value: metadata.producer.toString()},
            {label: labels.ui_Created,   value: created.toString()},
            {label: labels.ui_LastSaved, value: saved.toString()}]
        for reading in readings
        {
            let value = Latin1.trim(reading.value)
            if value.count
            {
                data.addText(reading.label, value)
            }
        }

        if .bookmarks.count
        {
            data.add(.Bookmarks, Format.toString("%", .bookmarks.count))
        }

        // Whether the pages carry text is known once the text the search reads has been
        // extracted, which the sheet starts and then waits for.
        .pdfView.extractText()
        let coverage = .pdfView.textCoverage()
        if coverage.complete
        {
            data.add(.TextLayer, .textLayerText(coverage.pictures, coverage.unreadable))
        }

        data.describe(sheet)
        if .xmp.rows.count
        {
            sheet.addSection(texts().ui_XmpProperties)
            .xmp.describe(sheet)
            if not .xmpPacket.isEmpty()
            {
                sheet.addReading(texts().ui_XmpPacketSize, Format.toString(texts().ui_XmpPacketBytes, .xmpPacket.count))
            }
        }

        .describeComponents(sheet)
    }
}

// Prefers the shortest fixed-point reading that still identifies the same PDF viewer value.
private func pagePointText(value: f32)->String
{
    if value == 0
    {
        return String.from("0")
    }

    for precision in 10
    {
        var buffer: ConcatBuffer
        StrConv.convertFloatInvariant(ref buffer, value, {fmt: 'f'_u8, precision: cast(s8, precision)})
        let text   = buffer.toString()
        let parsed = catch StrConv.parseF32Invariant(text) { continue }
        if parsed.eat == text.count and not parsed.ovf and parsed.value == value
        {
            return text
        }
    }

    // Nine significant digits round-trip every f32, including values with tiny magnitudes.
    var buffer: ConcatBuffer
    StrConv.convertFloatInvariant(ref buffer, value, {fmt: 'g'_u8, precision: 9})
    return buffer.toString()
}

// PDF boxes use lower-left and upper-right user-space coordinates.
private func pageBoxText(box: Math.Rectangle)->String
    => Format.toString("[% % % %]", pagePointText(box.x), pagePointText(box.y), pagePointText(box.right()), pagePointText(box.bottom()))

private func addPageBoxReading(sheet: *InfoSheet, label: string, box: Pdf.PageBox)
{
    if box.isEmpty()
    {
        return
    }

    var buffer: ConcatBuffer
    buffer.addBytes("[")
    for point, index in [box.left, box.bottom, box.right, box.top]
    {
        if index
        {
            buffer.addBytes(" ")
        }

        StrConv.convertFloatInvariant(ref buffer, point, {})
    }

    buffer.addBytes("]")
    let value = buffer.toString()
    sheet.addReading(label, value, copyValue: value)
}

// Formats the date at its authored precision and offset; unfamiliar syntax stays visible.
internal func pdfDateText(value: string)->String
{
    let source = Latin1.trim(value)
    let date   = Utf8.startsWith(source, "D:") ? source[2 until] : source
    var digits = 0_u64
    while digits < date.count and Latin1.isDigit(date[digits])
    {
        digits += 1
    }

    if digits < 4 or digits > 14 or digits % 2 != 0
    {
        return String.from(source)
    }

    const Separators = ["-", "-", " ", ":", ":"]
    var result = String.from(date[0 until 4])
    for component in (digits - 4) / 2
    {
        let start = 4 + component * 2
        result += Separators[component]
        result += date[start until start + 2]
    }

    let offset = date[digits until]
    if not offset.count
    {
        return result
    }

    if offset == "Z"
    {
        result += " UTC"
        return result
    }

    if offset.count < 3 or
       (offset[0] != '+' and offset[0] != '-') or
       not Latin1.isDigit(offset[1]) or
       not Latin1.isDigit(offset[2])
    {
        return String.from(source)
    }

    if offset.count == 3
    {
        return Format.toString("% %", result, offset)
    }

    if (offset.count != 6 and offset.count != 7) or
       offset[3] != '\'' or
       not Latin1.isDigit(offset[4]) or
       not Latin1.isDigit(offset[5]) or
       (offset.count == 7 and offset[6] != '\'')
    {
        return String.from(source)
    }

    return Format.toString("% %:%", result, offset[0 until 3], offset[4 until 6])
}

func createViewer(host: Viewer.Host)
{
    let services = host.services()
    let metrics  = host.contentParent().themeMetrics()
    let info     = host.createInfoGroup(Viewer.PageReadoutWidth + Viewer.ZoomSlotWidth + Viewer.ReadingCellSize)
    let commands = host.createCommandGroup(Viewer.pageArrowsWidth(metrics))
    let view     = Panel.create(host.contentParent(), info, commands, host.fileName(), services, canAskPassword: not host.isThumbnail() and not host.isEmbedded())
    host.attachView(view)
    view.outline = DocumentOutline.create(host)
    view.createPdfNavigation()
    view.outline.sigSelected += func|view|(_, index) { view.showBookmark(index) }
    view.outline.follow      = func|view|() { view.followReading() }

    // PDF text lives compressed inside the file, so the viewer extracts every page's text and
    // hands the host stable logical matches for counting and bidirectional navigation, a page at
    // a time as the extraction progresses on its worker.

    with var search: Viewer.SearchApi
    {
        .collectMatches = func|view|(text, options, progress, matches)->bool => view.collectMatches(text, options, progress, matches)
        .revealMatch    = func|view|(match, text)->bool => view.revealMatch(match, text)
        .matchBounds    = func|view|(match, bounds)->bool => view.searchBounds(match, bounds)
        .clear          = func|view|() => view.pdfView.clearSelection()
        .explainSearch  = func|view|(_)->String => view.explainSearch()
    }

    host.setSearch(search)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })

    var lifecycle = Viewer.loadLifecycle(view)
    lifecycle.readLoadingProgress = func|view|()->Viewer.LoadingProgress => view.loadingProgress.read()
    host.setLifecycle(lifecycle)
}
