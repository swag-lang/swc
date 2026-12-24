#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

// `name` gives the file a fixed name, for a golden whose window shows it.
internal func createPdfFixture(name = "")->String
{
    let fileName = name.count ? goldenTempFile(name) : Gui.Testing.tempFilePath("scope-pdf-", ".pdf")
    var document = Pdf.Document.create()
    document.metadata.title  = "Viewer fixture"
    document.metadata.author = "Swag Scope"
    var first = Pdf.Page.create(320, 220)
    first.addText("PDF viewer", 32, 28, 24, Color.fromArgb(Argb.Black))
    document.addPage(#move first)
    var second = Pdf.Page.create(320, 220)
    second.addText("Second page", 32, 28, 24, Color.fromArgb(Argb.Black))
    document.addPage(#move second)
    expect document.save(fileName)
    return fileName
}

internal func createMultipagePdfFixture(pageCount: u32)->String
{
    let fileName = Gui.Testing.tempFilePath("scope-pdf-pages-", ".pdf")
    var document = Pdf.Document.create()
    for index in 0 until pageCount
    {
        var page = Pdf.Page.create(300 + cast(f32, index % 5 * 5), 420)
        page.addText(Format.toString("Generated report page %", index + 1), 24, 32, 18, Color.fromArgb(Argb.Black))
        page.addText("Summary · analysis · references", 24, 76, 11, Color.fromArgb(Argb.Black))
        document.addPage(#move page)
    }

    expect document.save(fileName)
    return fileName
}

internal func settlePdfGallery(host: *HeadlessHost, view: *PdfDocument.Panel)
{
    Threading.waitUntil("the thumbnails of the gallery viewport", func|host, view|()->bool
    {
        view.requestThumbnails()
        if view.thumbnailTask.isPending()
        {
            view.thumbnailTask.wait()
        }

        host.pump()
        let range = view.gallery.visibleRange()
        return range.first >= view.thumbnailStart and
               range.end <= view.thumbnailStart + view.previewTextures.count
    })

}

// A long document can be browsed independently of the reading position. Only the visible
// neighborhood is rendered, even when navigating straight to its last page.
#test
{
    let fileName = createMultipagePdfFixture(1000)
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PdfDocument.Panel, window.currentView)
    Swag.require(view.pdfView.pageCount() == 1000 and not view.gallery.isVisible())
    Swag.require(view.previewTextures.isEmpty() and not view.thumbnailTask.isPending())
    window.sendCommandEvent(ViewerCommands.Outline)
    Swag.require(view.gallery.isVisible() and not view.navigationMode.isVisible())
    Swag.require(view.thumbnailScroll.position.y == view.outlinePanel.parent!.paddedClientRect().y)
    Swag.require(view.thumbnailScroll.surfaceRect().y <= window.documentPanel.surfaceRect().y + window.themeMetrics().floating_Inset)
    settlePdfGallery(ref host, view)
    Swag.require(view.thumbnailStart == 0 and view.previewTextures.count < 32)
    let zoom = view.pdfView.effectiveZoom()
    host.mouseWheel(view.gallery.surfaceRect().center(), -5)
    host.settleAnimations(window)
    Swag.require(view.gallery.scrollPos.y > 0 and
                 view.pdfView.pageIndex == 0 and
                 view.pdfView.effectiveZoom() == zoom)
    view.thumbnailScroll.setScrollPos(0, 2300)
    let anchor = view.gallery.visibleRange().first
    window.mainSplitter.setPaneSize(0, 420)
    let reflow = view.gallery.visibleRange()
    Swag.require(reflow.first <= anchor and anchor < reflow.end and view.pdfView.pageIndex == 0)
    view.pdfView.showPage(999)
    settlePdfGallery(ref host, view)
    let range = view.gallery.visibleRange()
    Swag.require(range.end == 1000 and view.thumbnailStart > 960 and view.previewTextures.count < 40)
    for texture in view.previewTextures
    {
        Swag.require(texture.isValid() and texture.width <= 192 and texture.height <= 192)
    }

    let point = view.gallery.cellRect(998).center() - view.gallery.scrollPos
    host.click(view.gallery.localToSurface(point))
    Swag.require(view.pdfView.pageIndex == 998)
    host.keyPress(.Home)
    Swag.require(view.pdfView.pageIndex == 0 and view.gallery.scrollPos.y == 0)
    settlePdfGallery(ref host, view)
}

// Exporting rasterizes one selected PDF page at the reader's stated 300 DPI without rewriting it.
#test
{
    let source = createPdfFixture()
    defer discard catch File.delete(source)
    let target = Gui.Testing.tempFilePath("scope-pdf-export-", ".png")
    defer discard catch File.delete(target)

    var host: HeadlessHost
    host.setup(640, 450)
    var reader        = expect Pdf.Reader.open(source)
    let originalPages = reader.pageCount()
    let originalSize  = (expect File.info(source)).size
    var session       = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, source)
    let view          = assume cast(*PdfDocument.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.resize(640, 420)
    view.applyLayout()
    view.pdfView.showPage(1)
    Swag.require(view.pdfView.pageIndex == 1)
    Swag.require(view.exportPageButton.isEnabled())
    Swag.require(expect PdfDocument.savePagePng(source, target, view.pdfView.pageIndex) == target)
    let image = expect Image.load(target)
    Swag.require(image.isValid() and image.width >= 1333 and image.height >= 916)
    reader = expect Pdf.Reader.open(source)
    Swag.require(reader.pageCount() == originalPages and (expect File.info(source)).size == originalSize)

    let asyncTarget = Gui.Testing.tempFilePath("scope-pdf-export-worker-", ".png")
    defer discard catch File.delete(asyncTarget)
    view.sendCommandEvent("scope.pdf.exportPage", ["page: 2", "dpi:", "300", "path:", asyncTarget.toString()])
    Swag.require(view.pageExporting)
    view.pageExportTask.wait()
    view.finishPageExport()
    Swag.require(not view.pageExporting and expect Image.load(asyncTarget).isValid())

    let rangeFolder = Gui.Testing.tempFilePath("scope-pdf-range-", "")
    expect Directory.create(rangeFolder)
    defer discard catch Directory.delete(rangeFolder, recurse: true)
    var range: PdfDocument.PageRange
    Swag.require(PdfDocument.parsePageRange("1-2", originalPages, ref range) and
                 range.first == 0 and
                 range.last == 1)
    for invalid in ["", "0-1", "2-1", "1-3", "one-two", "1-51"]
    {
        var rejected: PdfDocument.PageRange
        Swag.require(not PdfDocument.parsePageRange(invalid, originalPages, ref rejected), invalid)
    }

    var capped: PdfDocument.PageRange
    Swag.require(not PdfDocument.parsePageRange("1-51", 100, ref capped))
    view.startPageRangeExport(range, rangeFolder, "fixture", 150)
    view.pageExportTask.wait()
    view.finishPageExport()
    let firstExport = expect Image.load(PdfDocument.pageRangeFileName(rangeFolder, "fixture", 0))
    let lastExport  = expect Image.load(PdfDocument.pageRangeFileName(rangeFolder, "fixture", 1))
    Swag.require(firstExport.width == 667 and lastExport.width == 667 and firstExport.height == 459)
    var overwriteFailure: Swag.Error
    discard catch PdfDocument.savePageRange(source, rangeFolder, "fixture", 0, 1, 150) into overwriteFailure
    Swag.require(overwriteFailure.value() != null)

    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "PDF", host.theme)
    view.describeLens(ref entries)
    var found = false
    for entry in results.sections[0]!.entries where entry.title == PdfDocument.texts().ui_ExportPage
    {
        Swag.require(not entry.disabled)
        found = true
    }

    Swag.require(found)
    var rangeLens    = Lens.Results{}
    var rangeEntries = Viewer.LensEntries.create(ref rangeLens, "PDF", host.theme)
    view.describeLens(ref rangeEntries)
    found = false
    for entry in rangeLens.sections[0]!.entries where entry.title == PdfDocument.texts().ui_ExportRange
    {
        Swag.require(not entry.disabled)
        found = true
    }

    Swag.require(found)
}

// Files from different PDF producers and page encodings open as readable pages.
#test
{
    const Cases: [4] string = [
        "pdf/object-stream.pdf",
        "pdf/rotation.pdf",
        "pdf/jpeg.pdf",
        "pdf/ccitt.pdf"]
    for name in Cases
    {
        var reader = expect Pdf.Reader.open(scopeTestFixturePath(name))
        Swag.require(reader.pageCount() > 0, name)
        let page = expect reader.loadPage(0)
        Swag.require(page.width > 0 and page.height > 0, name)
    }
}

// A complete LLVM reference manual is a larger, real-world multipage PDF.
#test
{
    var reader = expect Pdf.Reader.open(scopeTestFixturePath("pdf/openmp-reference.pdf"))
    Swag.require(reader.pageCount() == 67)
    let first = expect reader.loadPage(0)
    let last  = expect reader.loadPage(66)
    Swag.require(first.width > 0 and first.height > 0)
    Swag.require(last.width > 0 and last.height > 0)

    // A real embedded-font document keeps searchable text through its opening and final index pages.
    let firstText = expect reader.loadPageText(0)
    let lastText  = expect reader.loadPageText(66)
    Swag.require(Utf8.contains(firstText, "LLVM OpenMP") and
                 Utf8.contains(lastText, "__kmpc_dispatch_init_4"))
}

// The mixed fixture keeps its first-page text searchable and renders its scanned attachment as a
// raster page with no extracted text layer.
#test
{
    var reader = expect Pdf.Reader.open(scopeTestFixturePath("pdf/mixed-text-scan.pdf"))
    Swag.require(reader.pageCount() == 2)
    let text = expect reader.loadPageText(0)
    Swag.require(Utf8.contains(text, "ALPHA marker is searchable"))

    var scanned = expect reader.loadPage(1)
    let image   = expect scanned.render({scale: 0.25, maxDimension: 256, maxPixels: 65_536})
    Swag.require(image.isValid() and image.width > 0 and image.height > 0)
    Swag.require(expect reader.loadPageText(1) == "")
}

#test
{
    let fileName = createPdfFixture()
    defer discard catch File.delete(fileName)

    var host: HeadlessHost
    host.setup(640, 450, dpiScale: 1.5)
    registerAppStrings(ref host.app.resources)
    defer discard catch host.app.setLanguage(ReferenceLanguage)

    host.theme.setDark()
    host.notify(.ThemeChanged)

    var result = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    Swag.require(result.view != null and result.commands != null and result.info != null)

    let view = assume cast(*PdfDocument.Panel, result.view)
    completeViewerBackgroundLoad(ref host, ref view.load)

    // The page view is the only content; the chevron of the page-turning margins waits hidden beside it.
    Swag.require(view.children.count == 2 and view.children.contains(cast(*Wnd, view.pdfView)))
    Swag.require(view.children.contains(cast(*Wnd, view.edges.cue)) and not view.edges.cue.isLocallyVisible())
    Swag.require(not view.thumbnailScroll.isVisible() and view.previewTextures.isEmpty())
    assertViewerInfoButton(view.zoomLabel)
    Swag.require(view.details == "PDF · 113 × 78 mm · Viewer fixture · Swag Scope")
    Swag.require(PdfDocument.paperText({842, 595}) == "A4" and PdfDocument.paperText({612, 792}) == "Letter")
    view.resize(640, 420)
    view.applyLayout()

    let pdf = view.pdfView
    Swag.require(pdf.pageCount() == 2 and pdf.pageIndex == 0)
    Swag.require(pdf.zoomMode == .FitPage and pdf.pageLayout == .Continuous)

    // Actual size shows one PDF point per 1/96 logical inch, and it is the 100 % of the readout,
    // as a picture's own pixels are; an explicit zoom multiplies the shown size exactly, with the
    // rasterization following the widget internally.
    pdf.actualSize()
    Swag.require(Math.isEqualEpsilon(pdf.effectiveZoom(), 96.0_f32 / 72.0, 0.001))
    Swag.require(view.zoomPercent() == 100 and view.zoomLabel.text() == Viewer.zoomText(100))
    let shown = pdf.effectiveZoom()
    pdf.setZoom(shown * 4)
    Swag.require(Math.isEqualEpsilon(pdf.effectiveZoom(), shown * 4, 0.001))

    let beforeZoomOut = pdf.effectiveZoom()
    var zoomOut       = KeyEvent{kind: .Pressed, key: .Subtract, modifiers: .Control}
    view.sendEvent(ref zoomOut)
    let zoomedOut = pdf.effectiveZoom()
    Swag.require(zoomedOut < beforeZoomOut)

    // The actual size takes Ctrl alone, as the zoom steps and the other viewers do.
    var shiftedActual = KeyEvent{kind: .Pressed, key: .D0, modifiers: .Control | .Shift}
    view.sendEvent(ref shiftedActual)
    Swag.require(pdf.effectiveZoom() == zoomedOut)
    var actual = KeyEvent{kind: .Pressed, key: .D0, modifiers: .Control}
    view.sendEvent(ref actual)
    Swag.require(Math.isEqualEpsilon(pdf.effectiveZoom(), 96.0_f32 / 72.0, 0.001))

    pdf.zoomToFit()
    Swag.require(pdf.zoomMode == .FitPage)

    // Fitting the width is the reading scale of a continuous document, and the shortcut the
    // viewer binds for it.
    var fitWidth = KeyEvent{kind: .Pressed, key: .W}
    view.sendEvent(ref fitWidth)
    Swag.require(pdf.zoomMode == .FitWidth)
    pdf.zoomToFit()

    Swag.require(not view.previousButton.isEnabled() and view.nextButton.isEnabled())
    pdf.showPage(1)
    Swag.require(pdf.pageIndex == 1)
    Swag.require(view.previousButton.isEnabled() and not view.nextButton.isEnabled())
    let oldTip  = String.from(view.pageLabel.toolTip)
    let oldZoom = pdf.effectiveZoom()
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    Swag.require(view.pageLabel.toolTip == appStrings().ui_GoToPage and view.pageLabel.toolTip != oldTip)
    Swag.require(view.previousButton.toolTip == appStrings().ui_PreviousPage and view.nextButton.toolTip == appStrings().ui_NextPage)
    Swag.require(view.zoomLabel.toolTip == PdfDocument.texts().ui_ZoomMenu)
    Swag.require(view.navigationMode.items[0]!.name.text == PdfDocument.texts().ui_Thumbnails)
    Swag.require(pdf.pageIndex == 1 and pdf.effectiveZoom() == oldZoom and pdf.zoomMode == .FitPage)
    expect host.app.setLanguage(ReferenceLanguage)
    host.notify(.LanguageChanged)
    Swag.require(view.pageLabel.toolTip == oldTip)
    Swag.require(view.goToTypedPage("1") and pdf.pageIndex == 0)
    Swag.require(not view.goToTypedPage("0") and not view.goToTypedPage("3") and not view.goToTypedPage("page"))
    Testing.assertContentFits(view)
}

// Pages and bookmarks share one pane. A wider pane fits more columns and a shorter window
// fits smaller pages without moving the document or changing the active navigation mode.
#test
{
    var host: HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    window.openFile(scopeTestFixturePath("pdf/document-outline.pdf"), remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PdfDocument.Panel, window.currentView)
    window.sendCommandEvent(ViewerCommands.Outline)
    Swag.require(view.outline!.isVisible() and view.navigationMode.isVisible() and not view.gallery.isVisible())
    view.navigationMode.setSelectedIndex(0)
    Swag.require(view.gallery.isVisible() and not view.outline.isVisible())
    window.mainSplitter.setPaneSize(0, 230)
    let narrow = view.gallery.columns
    window.mainSplitter.setPaneSize(0, 430)
    Swag.require(view.gallery.columns > narrow)
    let tall = view.gallery.cell.y
    window.resize(window.position.width, 340)
    window.applyLayout()
    Swag.require(view.gallery.cell.y < tall)
    window.sendCommandEvent(ViewerCommands.Outline)
    Swag.require(not view.gallery.isVisible())
    view.openPages()
    Swag.require(view.gallery.isVisible() and view.pdfView.pageIndex == 0)
    view.navigationMode.setSelectedIndex(1)
    view.outline.list.selectLine(1)
    Swag.require(view.pdfView.pageIndex == 1 and not view.gallery.isVisible())
    settlePdfGallery(ref host, view)
}

// In a grid the outline shortcut and thumbnail navigation belong to the active document.
#test
{
    var host: HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let first  = scopeTestFixturePath("pdf/mixed-text-scan.pdf")
    let second = scopeTestFixturePath("pdf/document-outline.pdf")
    workspace.openScene([first, second], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let book  = assume cast(*PdfDocument.Panel, scene.views[0].document!.currentView)
    let other = assume cast(*PdfDocument.Panel, scene.views[1].document!.currentView)
    host.click(book.pdfView.surfaceRect().center())
    host.shortcut(.O, .Control | .Shift)
    Swag.require(book.gallery.isVisible() and not other.outline!.isVisible())
    settlePdfGallery(ref host, book)
    host.click(book.gallery.localToSurface(book.gallery.cellRect(1).center() - book.gallery.scrollPos))
    Swag.require(book.pdfView.pageIndex == 1 and other.pdfView.pageIndex == 0)
    host.shortcut(.O, .Control | .Shift)
    Swag.require(not book.gallery.isVisible() and book.pdfView.pageIndex == 1)
}

func recordPdfFailure(view: *Wnd, reason: string)
{
    let message = cast(*String, unwrap view.userData)
    deref message = reason
}

// A host that only receives text still sees the PDF reader's familiar failure message.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-pdf-broken-", ".pdf")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, "broken")

    var message: String
    var host:    HeadlessHost
    host.setup(640, 420)
    var result = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root, services: {reportFailure: ref recordPdfFailure})
    Swag.require(result.view != null and result.commands != null)
    let view = assume cast(*PdfDocument.Panel, result.view)
    view.userData = ref message
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.failure.kind == .InvalidContent)
    Swag.require(view.failure.detail == "input has no PDF header")
    Swag.require(message == failureShape(appStrings().ui_FailureFormat, "input has no PDF header"))
}

// The viewer owns the search: PDF text lives compressed in the file, so only the viewer can
// walk pages and reveal a match.
#test
{
    let fileName = createPdfFixture()
    defer discard catch File.delete(fileName)

    var host: HeadlessHost
    host.setup(640, 450)

    var result = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    Swag.require(result.collectMatches != null and
                 result.revealMatch != null and
                 result.searchBounds != null and
                 result.clearSearch != null)

    let view = assume cast(*PdfDocument.Panel, result.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.resize(640, 420)
    view.applyLayout()

    var matches: Array!{Viewer.SearchMatch}
    collectViewerMatches(result.collectMatches, "second", ref matches)
    let revealed = matches.count == 1 and result.revealMatch(matches[0], "second")
    Swag.require(revealed)
    Swag.require(view.pdfView.pageIndex == 1)
    Swag.require(view.pdfView.selectedText() == "Second")

    // The page carrying the match is decoded on a worker, and the geometry of a match answers
    // once that page has landed, which is when the host's own poll picks the marker up.
    var bounds: Math.Rectangle
    Threading.waitUntil("the page of the match to be decoded", func|host = ref host, result = ref result, ref matches, ref bounds|()->bool
    {
        discard host.render()
        host.fireTimers()
        return result.searchBounds!(matches[0], ref bounds)
    })

    Swag.require(not bounds.isEmpty())
    result.clearSearch!()
    Swag.require(view.pdfView.selectedText().isEmpty())
    matches.clear()
    collectViewerMatches(unwrap result.collectMatches, "absent", ref matches)
    Swag.require(matches.isEmpty())
}

// A document that labels its pages names the page in view by its label beside its position, and
// the page dialog accepts a label as well as a position.
#test
{
    let fileName = Testing.tempFilePath("scope-pdf-labels-", ".pdf")
    defer discard catch File.delete(fileName)
    var source: String = "%PDF-1.7\n"
    source += "1 0 obj\n<< /Type /Catalog /Pages 2 0 R /PageLabels << /Nums [1 << /S /r >> 3 << /S /D >> 6 << /P (1-Cover) >>] >> >>\nendobj\n"
    source += "2 0 obj\n<< /Type /Pages /Count 7 /Kids [3 0 R 3 0 R 3 0 R 3 0 R 3 0 R 3 0 R 3 0 R] >>\nendobj\n"
    source += "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 40 30] /Resources << >> >>\nendobj\n"
    source += "trailer\n<< /Root 1 0 R >>\n%%EOF\n"
    discard expect File.writeAllText(fileName, source)

    var host: HeadlessHost
    host.setup(640, 360)
    var session = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, fileName)
    let view    = assume cast(*PdfDocument.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.resize(640, 360)
    view.applyLayout()
    Swag.require(view.pageLabels.count == 7)
    Swag.require(view.pageReadout() == Viewer.pageReading(.Page, 0, 7))

    Swag.require(view.goToTypedPage("II"))
    Swag.require(view.pdfView.pageIndex == 2, Format.toString("page %", view.pdfView.pageIndex))
    Swag.require(view.pageReadout() == "p. ii (3/7)")
    Swag.require(view.goToTypedPage("1-cover") and view.pdfView.pageIndex == 6)
    Swag.require(view.goToTypedPage("4") and view.pdfView.pageIndex == 3)
    Swag.require(not view.goToTypedPage("xiv"))

    // The lens answers `:` with a page, named by its label and its position.
    var windowHost: HeadlessHost
    let window = framedViewerWindow(ref windowHost, fileName, false)
    let shown  = assume cast(*PdfDocument.Panel, window.instances[window.activeChoiceIndex].view)
    window.lens.open(":ii")
    windowHost.finishAnimations()
    let row = (unwrap window.lens.results.sections[0]).entries[0]
    Swag.require(row.title == Format.toString(appStrings().lens_GoToPage, "ii (3)") and row.lead == "3")
    let arguments = CommandLine.argumentViews(row.arguments.toSlice())
    window.sendCommandEvent(row.commandId(), arguments.toSlice())
    window.lens.close()
    windowHost.finishAnimations()
    Swag.require(shown.pdfView.pageIndex == 2)
}

// The lens selects the text of the page in view and copies a selection, as the page's context
// menu does; with nothing selected, the copy is offered faint.
#test
{
    var host: HeadlessHost
    host.setup(640, 360)
    var session = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, scopeTestFixturePath("pdf/sample.pdf"))
    let view    = assume cast(*PdfDocument.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.resize(640, 360)
    view.applyLayout()
    discard host.render(view)

    func row(view: *PdfDocument.Panel, host: *HeadlessHost, title: string, results: *Lens.Results)->maybe *Lens.Entry
    {
        var entries = Viewer.LensEntries.create(results, "PDF", host.theme)
        view.describeLens(ref entries)
        for ref entry in results.sections[0]!.entries where entry.title == title
        {
            return entry
        }

        Swag.require(false, title)
        return null
    }

    var before: Lens.Results
    Swag.require((unwrap row(view, ref host, PdfDocument.texts().ui_CopyText, ref before)).disabled)
    var select: Lens.Results
    (unwrap row(view, ref host, PdfDocument.texts().ui_SelectPage, ref select)).run!()
    Swag.require(view.pdfView.hasSelection())

    discard catch Clipboard.resetFake()
    var copy: Lens.Results
    let entry = unwrap row(view, ref host, PdfDocument.texts().ui_CopyText, ref copy)
    Swag.require(not entry.disabled)
    entry.run!()
    Swag.require(not Clipboard.getString().isEmpty())

    // The zoom rows bear the names every reading viewer gives them.
    var zoom: Lens.Results
    (unwrap row(view, ref host, appStrings().cmd_ZoomIn, ref zoom)).run!()
    Swag.require(view.pdfView.zoomMode == .Free)

    // Actual size, which `Ctrl 0` reaches, has its row too: a point shown as the 1/72 inch it
    // measures. The row reads as chosen once the pages show at it, as the readout's 100 %.
    var actual: Lens.Results
    let actualRow = unwrap row(view, ref host, appStrings().cmd_ZoomReset, ref actual)
    Swag.require(not actualRow.checked)
    actualRow.run!()
    Swag.require(view.pdfView.zoomMode == .Free and view.pdfView.zoom == PdfView.ActualSizeZoom)
    var chosen: Lens.Results
    Swag.require((unwrap row(view, ref host, appStrings().cmd_ZoomReset, ref chosen)).checked)

    // The menu's percentages are of the same actual size the readout measures against.
    view.setZoomPercent(200)
    Swag.require(view.zoomPercent() == 200 and Math.isEqualEpsilon(view.pdfView.effectiveZoom(), 2 * PdfView.ActualSizeZoom, 0.001))

    // At the page view's limits, the step that cannot be taken reads as unavailable.
    view.pdfView.setZoom(PdfView.MaxZoom)
    var largest: Lens.Results
    Swag.require((unwrap row(view, ref host, appStrings().cmd_ZoomIn, ref largest)).disabled)
    var shrinkable: Lens.Results
    Swag.require(not (unwrap row(view, ref host, appStrings().cmd_ZoomOut, ref shrinkable)).disabled)
    view.pdfView.setZoom(PdfView.MinZoom)
    var smallest: Lens.Results
    Swag.require((unwrap row(view, ref host, appStrings().cmd_ZoomOut, ref smallest)).disabled)
}

// The information sheet says whether the pages carry text, without a search: once the text is
// extracted, a scanned document reads as pictures and a written one as text on every page.
#test
{
    for name, index in ["pdf/jpeg.pdf", "pdf/sample.pdf"]
    {
        var host: HeadlessHost
        host.setup(960, 680)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.resize(960, 680)
        window.openFile(scopeTestFixturePath(name))
        completeQueuedViewerFile(ref host, window)
        window.applyLayout()
        window.toggleInformation()

        let view = assume cast(*PdfDocument.Panel, window.instances[window.activeChoiceIndex].view)
        completeViewerBackgroundLoad(ref host, ref view.load)
        Threading.waitUntil("the text of the document to be extracted", func|host = ref host, view|()->bool
        {
            host.pump()
            return view.pdfView.textCoverage().complete
        })

        host.runFrames(1)
        window.infoSheet.selectPage(1)
        let text     = window.infoSheet.text()
        let expected = index == 0 ? PdfDocument.texts().ui_TextLayerNone : PdfDocument.texts().ui_TextLayerAll
        Swag.require(Utf8.contains(text, Format.toString("Text layer\n%", expected).toString()), text)
    }
}

// An open Information panel follows the actual PDF page when its dimensions change.
#test
{
    let fileName = createMultipagePdfFixture(2)
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    host.setup(960, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.resize(960, 680)
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)
    window.applyLayout()

    let view = assume cast(*PdfDocument.Panel, window.currentView)
    view.pdfView.setPageLayout(.Single)
    window.toggleInformation()
    window.infoSheet.selectPage(1)
    let first = window.infoSheet.text()
    Swag.require(Utf8.contains(first, "Displayed size\n300 × 420 pt"), first)
    Swag.require(Utf8.contains(first, "MediaBox\n[0 0 300 420]"), first)

    view.pdfView.showPage(1)
    host.pump()
    window.infoSheet.selectPage(1)
    let second = window.infoSheet.text()
    Swag.require(Utf8.contains(second, "Displayed size\n305 × 420 pt"), second)
    Swag.require(Utf8.contains(second, "MediaBox\n[0 0 305 420]"), second)
}

// Decimal page readings keep useful precision and provide complete coordinates to copy.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-pdf-decimal-geometry-", ".pdf")
    defer discard catch File.delete(fileName)
    var document = Pdf.Document.create()
    document.addPage(Pdf.Page.create(595.28, 841.89))
    document.addPage(Pdf.Page.create(595.2812, 841.8919))
    expect document.save(fileName)

    var host: HeadlessHost
    host.setup(960, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PdfDocument.Panel, window.currentView)
    view.pdfView.setPageLayout(.Single)
    window.toggleInformation()
    Threading.waitUntil("the text of the document to be extracted", func|host = ref host, view|()->bool
    {
        host.pump()
        return view.pdfView.textCoverage().complete
    })

    host.runFrames(1)
    let sheet = window.infoSheet
    let first = sheet.text()
    const MediaBox = "[0 0 595.28 841.89]"
    Swag.require(Utf8.contains(first, "Displayed size\n595.28 × 841.89 pt"), first)
    Swag.require(Utf8.contains(first, "MediaBox\n[0 0 595.28 841.89]"), first)
    host.focus(sheet)
    Clipboard.setString("")
    for 12 where Clipboard.getString() != MediaBox
    {
        host.keyPress(.Down)
        host.keyPress(.C, .Control)
    }

    Swag.require(Clipboard.getString() == MediaBox, Clipboard.getString())
    view.pdfView.showPage(1)
    host.pump()
    let second = sheet.text()
    Swag.require(Utf8.contains(second, "Displayed size\n595.2812 × 841.8919 pt"), second)
    Swag.require(Utf8.contains(second, "MediaBox\n[0 0 595.2812 841.8919]"), second)
}

// Information shows the PDF's own descriptive fields and dates separately from file metadata.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-pdf-metadata-", ".pdf")
    defer discard catch File.delete(fileName)
    var document = Pdf.Document.create()
    with document.metadata
    {
        .subject          = "River monitoring"
        .keywords         = "water, observations"
        .creator          = "Éditeur®"
        .creationDate     = "D:20240803101540+05'30'"
        .modificationDate = "D:202410"
    }

    document.addPage(Pdf.Page.create(320, 220))
    expect document.save(fileName)

    var host: HeadlessHost
    host.setup(960, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)
    window.toggleInformation()
    window.infoSheet.selectPage(1)

    let information = window.infoSheet.text()
    Swag.require(Utf8.contains(information, "Subject\nRiver monitoring"), information)
    Swag.require(Utf8.contains(information, "Keywords\nwater, observations"), information)
    Swag.require(Utf8.contains(information, "Creator\nÉditeur®"), information)
    Swag.require(Utf8.contains(information, "Created\n2024-08-03 10:15:40 +05:30"), information)
    Swag.require(Utf8.contains(information, "Last saved\n2024-10"), information)
    Swag.require(Utf8.contains(information, "Modified\n"), information)
    Swag.require(not Utf8.contains(information, "PDF producer"), information)
}

// XMP readings have their own source, and both valid and malformed packets export exactly.
#test
{
    const Packet = """
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description xmlns:descr="http://purl.org/dc/elements/1.1/" xmlns:meta="http://ns.adobe.com/xap/1.0/">
            <descr:title>Packet title</descr:title>
            <meta:MetadataDate>2024-08-03T10:15:40+05:30</meta:MetadataDate>
          </rdf:Description>
        </rdf:RDF>
        """
    var host: HeadlessHost
    host.setup(960, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())

    for markup, index in [Packet, "<incomplete>"]
    {
        let fileName = Gui.Testing.tempFilePath("scope-pdf-xmp-", ".pdf")
        defer discard catch File.delete(fileName)
        let exportName = Gui.Testing.tempFilePath("scope-pdf-xmp-export-", ".xmp")
        defer discard catch File.delete(exportName)
        let sourceBytes = Format.toString("%\r\n  ", markup)
        var document    = Pdf.Document.create()
        document.metadata.title = "Info title"
        document.xmpPacket.add(cast([..] const u8, sourceBytes.toString()))
        document.addPage(Pdf.Page.create(320, 220))
        expect document.save(fileName)

        window.openFile(fileName, remember: false)
        completeQueuedViewerFile(ref host, window)
        let view = assume cast(*PdfDocument.Panel, window.currentView)
        Swag.require(view.pdfView.pageCount() == 1)
        window.toggleInformation()
        window.infoSheet.selectPage(1)
        let information = window.infoSheet.text()
        Swag.require(Utf8.contains(information, "Title\nInfo title"), information)
        Swag.require(Utf8.contains(information, "XMP Metadata"), information)
        Swag.require(Utf8.contains(information, Format.toString("Packet size\n% bytes", sourceBytes.count).toString()), information)
        expect view.exportXmpPacket(exportName)
        let saved = expect File.readAllBytes(exportName)
        Swag.require(Slice.equals(saved.toSlice(), cast([..] const u8, sourceBytes.toString())))
        if not index
        {
            Swag.require(Utf8.contains(information, "XMP descr:title\nPacket title"), information)
            Swag.require(Utf8.contains(information, "XMP meta:MetadataDate\n2024-08-03 10:15:40 +05:30"), information)

            // Wait for the background text-layer reading to refresh the sheet before selecting.
            Threading.waitUntil("the text of the document to be extracted", func|host = ref host, view|()->bool
            {
                host.pump()
                return view.pdfView.textCoverage().complete
            })

            host.runFrames(1)
            host.focus(window.infoSheet)
            const OriginalDate = "2024-08-03T10:15:40+05:30"
            Clipboard.setString("")
            for 12 where Clipboard.getString() != OriginalDate
            {
                host.keyPress(.Down)
                host.keyPress(.C, .Control)
            }

            Swag.require(Clipboard.getString() == OriginalDate, Clipboard.getString())
        }
        else
        {
            Swag.require(Utf8.contains(information, "XMP packet cannot be inspected"), information)
            Swag.require(not Utf8.contains(information, "Packet title"), information)
        }

        window.closeInformation()
        window.closeFile()
    }
}

// Presentation fits one page, turns with the keyboard, and restores the prior reading.
#test
{
    let fileName = createMultipagePdfFixture(4)
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    host.setup(960, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PdfDocument.Panel, window.currentView)
    let pdf  = view.pdfView
    pdf.setZoom(1.5)
    pdf.showPosition(1, {0, 80})
    let reading = pdf.readingPosition()
    let page    = pdf.pageIndex

    host.keyPress(.P, .Control | .Shift)
    Swag.require(window.fullScreen and window.presentsPdf(view))
    Swag.require(pdf.pageLayout == .Single and pdf.zoomMode == .FitPage and pdf.pageIndex == page)
    host.keyPress(.Right)
    Swag.require(pdf.pageIndex == page + 1)
    window.sendCommandEvent(ViewerCommands.Dismiss)

    let restored = pdf.readingPosition()
    Swag.require(not window.fullScreen and not window.presentsPdf(view) and pdf.pageLayout == .Continuous)
    Swag.require(restored.pageIndex == reading.pageIndex and Math.abs(restored.point.y - reading.point.y) < 1)
    Swag.require(restored.zoomMode == .Free and restored.zoom == 1.5)

    // A presentation started inside ordinary full screen goes back to it on F11.
    window.setFullScreen(true)
    Swag.require(window.togglePdfPresentation(view))
    window.sendCommandEvent(ViewerCommands.FullScreen)
    Swag.require(window.fullScreen and not window.presentsPdf(view) and pdf.pageLayout == .Continuous)
    window.setFullScreen(false)

    Swag.require(window.togglePdfPresentation(view))
    window.sendCommandEvent(ViewerCommands.Close)
    Swag.require(not window.fullScreen and not window.endPdfPresentation())
}

// Switching tabs ends presentation before the workspace captures the document's reading state.
#test
{
    let fileName = createMultipagePdfFixture(4)
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PdfDocument.Panel, window.currentView)
    Swag.require(view.pdfView.restoreReadingPosition({pageIndex: 0, point: {0, 420}, zoomMode: .Free, zoom: 1.5, gapOffset: 7}))
    let reading = view.pdfView.readingPosition()
    Swag.require(reading.pageIndex == 0 and Math.abs(reading.gapOffset - 7) < 0.01)

    Swag.require(window.togglePdfPresentation(view))
    Swag.require(window.fullScreen and window.presentsPdf(view))
    view.pdfView.nextPage()
    workspace.newTab()
    Swag.require(not window.fullScreen and not window.endPdfPresentation())

    workspace.selectScene(0)
    let reopened = workspace.activeDocument()
    completeQueuedViewerFile(ref host, reopened)
    let restored = assume cast(*PdfDocument.Panel, reopened.currentView)
    let returned = restored.pdfView.readingPosition()
    Swag.require(returned.pageIndex == reading.pageIndex and returned.point == reading.point)
    Swag.require(Math.abs(returned.gapOffset - reading.gapOffset) < 0.01)
    Swag.require(restored.pdfView.pageLayout == .Continuous and restored.pdfView.zoomMode == .Free)
    Swag.require(restored.pdfView.effectiveZoom() == 1.5)
}

// The page controls float over the document like a video's transport: the document keeps its
// whole area, the pointer brings the controls back, and they leave once it rests.
#test
{
    let fileName = createPdfFixture()
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, fileName, true)
    Swag.require(window.currentView is PdfDocument.Panel)
    Swag.require(window.documentPanel.margin.w == 0 and window.usesTimedViewerBar())
    window.notePointer(window.pointerPosition + Math.Point{1, 0})
    Swag.require(window.viewerBar.isLocallyVisible() and window.documentArea().contains(window.viewerBar.position))
    window.concealViewerBar()
    Swag.require(not window.viewerBar.isLocallyVisible() and not window.viewerBarShown)
    window.notePointer(window.pointerPosition + Math.Point{1, 0})
    Swag.require(window.viewerBar.isLocallyVisible())
}
