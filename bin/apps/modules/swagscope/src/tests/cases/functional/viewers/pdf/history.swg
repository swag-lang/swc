#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Viewers

// A bookmark jump can be undone and redone, each return restoring the place and the zoom the
// reader had; a new jump after a return drops the branch that return had left ahead.
#test
{
    var host: HeadlessHost
    host.setup(640, 360)
    var session = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, scopeTestFixturePath("pdf/document-outline.pdf"))
    let view    = assume cast(*PdfDocument.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.resize(640, 360)
    view.applyLayout()

    let pdf = view.pdfView
    Swag.require(not view.history.canGoBack() and not view.history.canGoForward())
    pdf.setZoom(1)
    pdf.showPosition(0, {0, 120})

    view.showBookmark(1)
    Swag.require(pdf.pageIndex == 1 and view.history.canGoBack() and not view.history.canGoForward())
    pdf.zoomToFitWidth()

    view.goBack()
    Swag.require(pdf.pageIndex == 0 and pdf.zoomMode == .Free and pdf.effectiveZoom() == 1)
    Swag.require(not view.history.canGoBack() and view.history.canGoForward())

    view.goForward()
    Swag.require(pdf.pageIndex == 1 and pdf.zoomMode == .FitWidth)
    Swag.require(view.history.canGoBack() and not view.history.canGoForward())

    view.goBack()
    Swag.require(view.history.canGoForward())
    view.showBookmark(2)
    Swag.require(pdf.pageIndex == 2 and not view.history.canGoForward())
}

// Only a jump that moves the reader is remembered: a group bookmark and a refused page number
// leave the history alone, and a typed page is a jump like a bookmark.
#test
{
    var host: HeadlessHost
    host.setup(640, 360)
    var session = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, scopeTestFixturePath("pdf/document-outline.pdf"))
    let view    = assume cast(*PdfDocument.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.resize(640, 360)
    view.applyLayout()

    view.showBookmark(3)
    view.showBookmark(99)
    Swag.require(not view.goToTypedPage("0") and not view.goToTypedPage("page"))
    Swag.require(not view.history.canGoBack())
    view.goBack()
    view.goForward()
    Swag.require(view.pdfView.pageIndex == 0)

    Swag.require(view.goToTypedPage("2") and view.pdfView.pageIndex == 1)
    Swag.require(view.history.canGoBack())
    view.goBack()
    Swag.require(view.pdfView.pageIndex == 0)
}

// Only a click follows a local link. A drag and a URI annotation leave page/history unchanged.
#test
{
    let fileName = Testing.tempFilePath("scope-pdf-link-history-", ".pdf")
    defer discard catch File.delete(fileName)
    var document = Pdf.Document.create()
    var first    = Pdf.Page.create(320, 220)
    first.addPageLink({120, 84, 80, 52}, 1, {0, 80})
    first.addUriLink({120, 155, 80, 28}, "https://example.test/")
    document.addPage(#move first)
    document.addPage(Pdf.Page.create(320, 540))
    expect document.save(fileName)

    var host: HeadlessHost
    host.setup(640, 360)
    defer host.shutdown()
    var session = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, fileName)
    let view    = assume cast(*PdfDocument.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.resize(640, 360)
    view.applyLayout()

    let pdf = view.pdfView
    pdf.setPageLayout(.Single)
    pdf.setZoom(1)
    discard host.render(view)
    let canvas    = unwrap pdf.childById("gui.pdf.canvas")
    var localLink = canvas.surfaceRect().center()
    canvas.surface!.surfaceToScreen(ref localLink)

    host.click(localLink + Math.Point{0, 55})
    host.drag(localLink, localLink + Math.Point{26, 0})
    Swag.require(pdf.pageIndex == 0 and not view.history.canGoBack())

    host.mouseDown(localLink)
    Swag.require(pdf.pageIndex == 0)
    host.mouseUp(localLink)
    Swag.require(pdf.pageIndex == 1 and view.history.canGoBack())
    Swag.require(Math.isEqualEpsilon(pdf.readingPosition().point.y, 80, 0.5))

    view.goBack()
    Swag.require(pdf.pageIndex == 0 and pdf.zoomMode == .Free and pdf.effectiveZoom() == 1)
    view.goForward()
    Swag.require(pdf.pageIndex == 1 and Math.isEqualEpsilon(pdf.readingPosition().point.y, 80, 0.5))
}

// Alt and the arrows walk the history from the page itself, and the lens names both steps in
// the reader's language, each faint while it has nowhere to go.
#test
{
    var host: HeadlessHost
    host.setup(640, 360)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    var session = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, scopeTestFixturePath("pdf/document-outline.pdf"))
    let view    = assume cast(*PdfDocument.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.resize(640, 360)
    view.applyLayout()

    view.showBookmark(1)
    view.pdfView.setFocus()
    host.keyPress(.Left, .Alt)
    Swag.require(view.pdfView.pageIndex == 0)
    host.keyPress(.Right, .Alt)
    Swag.require(view.pdfView.pageIndex == 1)

    expect host.app.setLanguage("fr")
    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "PDF", host.theme)
    view.describeLens(ref entries)
    var back, forward: maybe *const Lens.Entry
    for ref entry in entries.section!.entries
    {
        if entry.title == "Retour dans le document"
        {
            back = entry
        }
        else if entry.title == "Avancer dans le document"
        {
            forward = entry
        }
    }

    Swag.require(back != null and forward != null)
    Swag.require(not back.disabled and forward.disabled)
}

// A search jump carries the reading corner and zoom in both directions. Rejected hits and
// repeated reveals on the current page leave the history alone.
#test
{
    let fileName = Testing.tempFilePath("scope-pdf-search-history-", ".pdf")
    defer discard catch File.delete(fileName)
    var document = Pdf.Document.create()
    var first    = Pdf.Page.create(760, 1400)
    var second   = Pdf.Page.create(760, 1400)
    first.addText("Origin", 48, 80, 20, Color.fromArgb(Argb.Black))
    second.addText("Destination", 50, 900, 20, Color.fromArgb(Argb.Black))
    document.addPage(#move first)
    document.addPage(#move second)
    expect document.save(fileName)

    var host: HeadlessHost
    host.setup(640, 360)
    defer host.shutdown()
    var session = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, fileName)
    let view    = assume cast(*PdfDocument.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.resize(640, 360)
    view.applyLayout()

    let pdf = view.pdfView
    pdf.setPageLayout(.Single)
    pdf.setZoom(1.25)
    let reveal  = unwrap session.revealMatch
    let collect = unwrap session.collectMatches
    Swag.require(not reveal(Viewer.SearchMatch{2, 0, 0, 1}, "missing"))
    var matches: Array!{Viewer.SearchMatch}
    collectViewerMatches(collect, "Origin", ref matches)
    Swag.require(matches.count == 1 and reveal(matches[0], "Origin"))
    Swag.require(not view.history.canGoBack())

    pdf.showPosition(0, {48, 410})
    let origin = pdf.readingPosition()
    Swag.require(origin.pageIndex == 0 and origin.point.x > 0 and origin.point.y > 0)
    matches.clear()
    collectViewerMatches(collect, "Destination", ref matches)
    Swag.require(matches.count == 1 and reveal(matches[0], "Destination"))
    Swag.require(pdf.pageIndex == 1 and view.history.canGoBack())

    // Return before the viewer is pumped to publish any deferred search rendering.
    view.goBack()
    host.fireTimers()
    let returned = pdf.readingPosition()
    Swag.require(returned.pageIndex == 0 and returned.zoom == origin.zoom)
    Swag.require(Math.isEqualEpsilon(returned.point.x, origin.point.x, 0.5))
    Swag.require(Math.isEqualEpsilon(returned.point.y, origin.point.y, 0.5))
    Swag.require(not view.history.canGoBack() and view.history.canGoForward())

    view.goForward()
    Swag.require(pdf.pageIndex == 1 and pdf.selectedText() == "Destination")
    Swag.require(reveal(matches[0], "Destination"))
    pdf.setZoom(1.7)
    pdf.showPosition(1, {42, 500})
    let destination = pdf.readingPosition()
    view.goBack()
    Swag.require(pdf.pageIndex == 0 and pdf.effectiveZoom() == origin.zoom and not view.history.canGoBack())
    view.goForward()
    let forwarded = pdf.readingPosition()
    Swag.require(forwarded.pageIndex == 1 and forwarded.zoom == destination.zoom)
    Swag.require(Math.isEqualEpsilon(forwarded.point.x, destination.point.x, 0.5))
    Swag.require(Math.isEqualEpsilon(forwarded.point.y, destination.point.y, 0.5))
}
