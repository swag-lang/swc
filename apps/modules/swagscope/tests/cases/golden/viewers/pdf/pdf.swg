#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

// Pins the PDF controls inside the application's real line of readings. The line measures viewer
// contributions before positioning them, so every fixed page and zoom cell must report the width
// its docking pass will consume.
#[Swag.TestTag("golden")]
#test
{
    let fileName = createPdfFixture()
    defer discard catch File.delete(fileName)

    var host: HeadlessHost
    host.setup(ViewerWindow.MinWidth, ViewerReadingLine.Height + ViewerWindow.BarHeight)
    host.root.backgroundStyle = .View
    host.root.padding         = {8, 0, 8, 0}

    let document = Wnd.create!{Wnd}(ref host.root)
    document.hide()
    let foot   = createTestViewerFoot(ref host.root)
    let layout = foot.readings

    var result = openTestViewer(PdfDocument.viewerPlugin(), document, fileName, commandParent: foot.commands, infoParent: layout)
    Swag.require(result.view != null and result.info != null)
    let view = assume cast(*PdfDocument.Panel, result.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    layout.details.setText(view.details)
    host.root.applyLayout()
    layout.computeLayout()
    standTestCommands(foot, unwrap result.commands)

    // The arrows float in the transport; the page reads on the line, before the export and the zoom.
    Swag.require(result.info.position.width == view.pageLabel.position.width + Viewer.ZoomSlotWidth + Viewer.ReadingCellSize)
    Swag.require(view.pageLabel.parent == result.info and view.pageLabel.text() == Viewer.pageReading(.Page, 0, 2))
    Swag.require(view.previousButton.position.right() <= view.nextButton.position.x)
    Swag.require(view.pageLabel.surfaceRect().right() <= view.exportPageButton.surfaceRect().x)
    Swag.require(view.nextButton.surfaceRect().bottom() <= view.zoomLabel.surfaceRect().y)

    var image = host.render(ref host.root)
    assertScopeImageGolden(ref image, "viewer.pdf.info-bar")
}

// A document is paper standing on the ground of the window; its outline opens only on demand.
#[Swag.TestTag("golden")]
#test
{
    let fileName = goldenTempFile("scope-pdf-page.pdf")
    defer discardIsolatedScopeFixture(fileName)
    var document = Pdf.Document.create()
    for title in ["Introduction", "Results"]
    {
        var page = Pdf.Page.create(595, 842)
        page.addText(title, 72, 72, 28, Color.fromArgb(Argb.Black))
        document.addPage(#move page)
    }

    expect document.save(fileName)

    var host: HeadlessHost
    host.setup(960, 640)
    shipFrame(ref host)
    host.theme.setLight()
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
    host.notify(.ThemeChanged)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.resize(960, 640)
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PdfDocument.Panel, window.currentView)
    completeViewerBackgroundLoad(ref host, ref view.load)

    window.applyLayout()
    host.settleAnimations(window, 4)

    Swag.require(not window.currentSidePanelHost!.isLocallyVisible())
    var image = host.render(window)
    assertScopeImageGolden(ref image, "viewer.pdf.page.paper")
}

// The page gallery shares the document canvas. Both the scanned sheet and the text page
// keep their own proportions, with a frame marking the page being read.
#[Swag.TestTag("golden")]
#test
{
    var host: HeadlessHost
    let workspace = testWorkspace(ref host, width: 920, height: 550)
    defer host.shutdown()
    let window = workspace.primary
    let path   = isolatedScopeFixture("pdf/mixed-text-scan.pdf")
    defer discardIsolatedScopeFixture(path)
    window.openFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PdfDocument.Panel, window.currentView)
    view.openPages()
    settlePdfGallery(ref host, view)
    settlePdfPages(ref host, window, view.pdfView)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "viewer.pdf.pages.encre")
}

// A compact document with authored bookmarks opens directly to its searchable outline.
#[Swag.TestTag("golden")]
#test
{
    var host: HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 820, height: 470)
    defer host.shutdown()
    let window = workspace.primary
    let path   = isolatedScopeFixture("pdf/document-outline.pdf")
    defer discardIsolatedScopeFixture(path)
    window.openFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    window.sendCommandEvent(ViewerCommands.Outline)
    let view = assume cast(*PdfDocument.Panel, window.currentView)
    settleOutline(ref host, unwrap view.outline)
    settlePdfPages(ref host, window, view.pdfView)

    // The bar over the page withdraws on a timer, which the waits above may or may not have reached.
    window.revealViewerBar()
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "viewer.pdf.bookmarks.paper")
}

// A booklet read as spreads: the cover stands alone on the right, and its pages stand turned.
#[Swag.TestTag("golden")]
#test
{
    let fileName = goldenTempFile("scope-pdf-booklet.pdf")
    defer discardIsolatedScopeFixture(fileName)
    var document = Pdf.Document.create()
    for title in ["Field Notes", "Spring", "Summer", "Autumn"]
    {
        var page = Pdf.Page.create(420, 300)
        page.addText(title, 40, 40, 30, Color.fromArgb(Argb.Black))
        document.addPage(#move page)
    }

    expect document.save(fileName)

    var host: HeadlessHost
    host.setup(900, 640)
    shipFrame(ref host)
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
    host.notify(.ThemeChanged)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.resize(900, 640)
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PdfDocument.Panel, window.currentView)
    completeViewerBackgroundLoad(ref host, ref view.load)
    window.applyLayout()
    view.pdfView.setPageLayout(.ContinuousFacing)
    view.pdfView.setCoverPage(true)
    view.setRotation(1)
    view.pdfView.setZoom(0.7)

    // A page answers a selection once it is decoded, and every page of the picture has to be.
    for index in 4_u64
    {
        view.pdfView.showPage(index)
        settlePdfPages(ref host, window, view.pdfView)
        view.pdfView.selectAll()
        Swag.require(view.pdfView.hasSelection())
        view.pdfView.clearSelection()
    }

    view.pdfView.showPage(0)
    settlePdfPages(ref host, window, view.pdfView)
    host.settleAnimations(window, 4)
    var image = host.render(window)
    assertScopeImageGolden(ref image, "viewer.pdf.booklet.encre")
}
