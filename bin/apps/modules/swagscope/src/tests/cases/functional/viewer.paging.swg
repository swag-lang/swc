#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Viewers

// Returns the screen point `x` logical units from the left edge of `stage`, at its mid-height.
func stagePoint(stage: *Wnd, x: f32)->Math.Point
{
    let rect = stage.surfaceRect()
    var pt   = Math.Point{rect.x + x, rect.vertCenter()}
    stage.surface!.surfaceToScreen(ref pt)
    return pt
}

// A paged document reads its position on the reading line, as `p. 1 / 2`, and a click on it opens
// Go to Page; the transport floating over the document keeps only the two arrows.
#test
{
    let fileName = createPdfFixture()
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let pdf    = assume cast(*PdfDocument.Panel, window.currentView)
    Swag.require(pdf.pageLabel.parent == window.currentInfo and pdf.pageLabel.text() == "p. 1 / 2")
    Swag.require(pdf.pageLabel.toolTip == appStrings().ui_GoToPage)
    Swag.require(pdf.previousButton.parent == window.currentCommands and pdf.nextButton.parent == window.currentCommands)
    Swag.require(pdf.pageLabel.surfaceRect().right() <= pdf.zoomLabel.surfaceRect().x)

    host.clickModalButtonWhenShown(Dialog.BtnCancel)
    host.clickWnd(pdf.pageLabel)
    Swag.require(host.autoHandled and pdf.pdfView.pageIndex == 0)

    // The keys still turn the page from the document, and the reading follows.
    window.viewerFocusTarget()?.setFocus()
    host.keyPress(.PageDown, .Control)
    Swag.require(pdf.pdfView.pageIndex == 1 and pdf.pageLabel.text() == "p. 2 / 2")
}

// A click in the margin beside the page turns it, and a faint chevron shows the way while the
// pointer rests there; a side with nowhere to go shows nothing, and the page keeps its own clicks.
#test
{
    let fileName = createPdfFixture()
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let pdf    = assume cast(*PdfDocument.Panel, window.currentView)
    let stage  = pdf.surfaceRect()
    let page   = pdf.pageBounds()
    let reach  = pdf.edges.reach()
    let widest = pdf.themeMetrics().pageEdge_Width
    Swag.require(page.x - stage.x > widest and stage.right() - page.right() > widest)
    Swag.require(reach.left == widest and reach.right == widest)

    // The first page has nothing before it.
    host.moveMouse(stagePoint(pdf, widest * 0.5))
    Swag.require(not pdf.edges.cue.isLocallyVisible())
    host.click(stagePoint(pdf, widest * 0.5))
    Swag.require(pdf.pdfView.pageIndex == 0)

    // The right margin turns on, short of the scrollbar at the edge of the view.
    let forward = stagePoint(pdf, stage.width - widest * 0.75)
    host.moveMouse(forward)
    Swag.require(pdf.edges.cue.isLocallyVisible() and pdf.edges.cue.side == 1)
    Swag.require(pdf.edges.cue.surfaceRect().x >= page.right())
    host.click(forward)
    Swag.require(pdf.pdfView.pageIndex == 1 and pdf.pageLabel.text() == "p. 2 / 2")
    Swag.require(not pdf.edges.cue.isLocallyVisible())

    // The left margin turns back; a click on the page itself turns nothing.
    host.click(stagePoint(pdf, widest * 0.5))
    Swag.require(pdf.pdfView.pageIndex == 0)
    host.click(stagePoint(pdf, pdf.pageBounds().horzCenter() - stage.x))
    Swag.require(pdf.pdfView.pageIndex == 0)
}

// A slide read as text takes nearly the whole width: the zones keep only the margin beside it.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/geometry.pptx"), true)
    let deck   = assume cast(*Pptx.Panel, window.currentView)
    deck.setTextMode(true)
    let least = deck.themeMetrics().pageEdge_MinWidth
    let reach = deck.edges.reach()
    Swag.require(reach.left >= least and reach.left < deck.themeMetrics().pageEdge_Width)
    Swag.require(deck.slideLabel.text() == "slide 1 / 2" and deck.slideLabel.parent == window.currentInfo)
    host.click(stagePoint(deck, deck.surfaceRect().width - reach.right * 0.5))
    Swag.require(deck.slide == 1 and deck.slideLabel.text() == "slide 2 / 2")
}

// A comic read from right to left turns on from its left margin.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("cbz/comic.cbz"), false)
    let comic  = assume cast(*Comic.Panel, window.currentView)
    Swag.require(comic.pageLabel.text() == "p. 1 / 2" and comic.pageLabel.parent == window.currentInfo)
    Swag.require(comic.pageBounds().width > 0)
    comic.toggleReadingDirection()
    host.click(stagePoint(comic, comic.edges.reach().left * 0.5))
    completeQueuedViewerFile(ref host, window)
    Swag.require(comic.activePage == 1 and comic.pageLabel.text() == "p. 2 / 2")
}
