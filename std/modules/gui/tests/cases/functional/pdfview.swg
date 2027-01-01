#global private

using Core, Pixel, Pdf

func pdfViewFixture()->String
{
    let fileName = Testing.tempFilePath("gui-pdfview-", ".pdf")
    var document = Document.create()
    var first    = Page.create(320, 220)
    first.addText("PDF viewer", 32, 28, 24, Color.fromArgb(Argb.Black))
    document.addPage(#move first)
    var second = Page.create(320, 220)
    second.addText("Second page", 32, 28, 24, Color.fromArgb(Argb.Black))
    document.addPage(#move second)
    expect document.save(fileName)
    return fileName
}

// A document whose first page carries one image and whose second page carries none.
func pdfViewImageFixture()->String
{
    let fileName = Testing.tempFilePath("gui-pdfview-image-", ".pdf")
    var art      = Image.create(8, 8, .BGRA8)
    art.clear()
    var document = Document.create()
    var first    = Page.create(200, 100)
    first.addImage(art, 20, 20, 80, 40)
    document.addPage(#move first)
    var second = Page.create(200, 100)
    second.addText("no image", 10, 10, 12, Color.fromArgb(Argb.Black))
    document.addPage(#move second)
    expect document.save(fileName)
    return fileName
}

func pdfViewBlankMiddleFixture()->String
{
    let fileName = Testing.tempFilePath("gui-pdfview-blank-middle-", ".pdf")
    var document = Document.create()
    var first    = Page.create(320, 220)
    first.addText("A", 32, 28, 24, Color.fromArgb(Argb.Black))
    document.addPage(#move first)
    document.addPage(Page.create(320, 220))
    var last = Page.create(320, 220)
    last.addText("B", 32, 28, 24, Color.fromArgb(Argb.Black))
    document.addPage(#move last)
    expect document.save(fileName)
    return fileName
}

// Counts the painted pixels proving a page reached the frame: the white page ground, and
// the dark marks of its text.
func countPageEvidence(image: *const Image)->struct { paper: u64, ink: u64 }
{
    var result: #returntype
    for y in image.height
    {
        for x in image.width
        {
            let color = image.pixelColor(x, y)
            if color.r > 250 and color.g > 250 and color.b > 250
            {
                result.paper += 1
            }
            else if color.r < 80 and color.g < 80 and color.b < 80
            {
                result.ink += 1
            }
        }
    }

    return result
}

// A document opened and decoded away from the widget is published without reopening it.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var reader = #move expect Reader.open(fileName.toString())
    var page   = #move expect reader.loadPage(0)
    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    view.exchangeDocument(ref reader, ref page)
    Swag.require(view.pageCount() == 2 and view.pageIndex == 0)
    Swag.require(reader.pageCount() == 0)

    // The page the host decoded is the one the view holds; nothing decoded it a second time.
    Swag.require(view.cache.isResident(0) and not view.cache.isResident(1))
}

// A document is laid out from its page tree, so the whole of it is scrollable before a single
// page has been decoded.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)

    let view = PdfView.create(ref host.root)
    view.resize(800, 560)
    view.applyLayout()
    expect view.open(guiTestFixturePath("llvm-polly-kernelgen-ncar-2012-slides.pdf"))
    Swag.require(view.pageCount() == 28)
    Swag.require(view.cache.pages.isEmpty())

    // Every page contributes its own height to the column, and the column is what the scroll
    // frame publishes.
    let content = view.contentSize()
    Swag.require(content.y > 20 * view.pageRect(0).height)
    Swag.require(Math.isEqualEpsilon(view.scroll.scrollSize.y, content.y, 0.5))
    Swag.require(view.pageRect(27).y > view.pageRect(26).y)
}

// A real multi-megabyte document keeps its mapped source, a lightweight page index, and a bounded
// number of decoded pages. Walking the whole document twice must replace page resources rather
// than cache a second document's worth of streams, fonts, paths and images.
#test
{
    let allocator = Swag.defaultAllocator()
    let baseline  = allocator.stats()

    var host: Testing.HeadlessHost
    host.setup(800, 600)

    let view = PdfView.create(ref host.root)
    view.resize(800, 560)
    view.applyLayout()
    expect view.open(guiTestFixturePath("llvm-polly-kernelgen-ncar-2012-slides.pdf"))
    Swag.require(view.pageCount() == 28)

    for pageIndex in view.pageCount()
    {
        view.showPage(pageIndex)
        settlePdfView(ref host, view)
    }

    // The decoded pages are bounded by both of the view's limits, and the document itself — its
    // mapped source, its object index and the faces it resolved — is what the rest holds.
    let firstPass = allocator.stats()
    Swag.require(view.cache.pages.count <= PdfView.ResidentPageLimit)
    Swag.require(view.cache.memoryUsage() <= PdfView.ResidentPageBudget)
    Swag.require(firstPass.sizeAlloc < baseline.sizeAlloc + 128 * 1024 * 1024)

    // What the decoding tasks hold when a walk ends moves by more than a megabyte from one walk to
    // the next, so one sample is not a growth. A document kept twice never comes back down.
    var settled = false
    for _ in 3
    {
        for pageIndex in view.pageCount()
        {
            view.showPage(pageIndex)
            settlePdfView(ref host, view)
        }

        let nextPass = allocator.stats()
        Swag.require(view.cache.pages.count <= PdfView.ResidentPageLimit)
        Swag.require(nextPass.sizeAlloc < baseline.sizeAlloc + 128 * 1024 * 1024)
        settled = nextPass.sizeAlloc <= firstPass.sizeAlloc + 2 * 1024 * 1024
        if settled
        {
            break
        }
    }

    Swag.require(settled)
}

// The view paints decoded pages straight through the widget's painter: one rendered frame shows
// the page ground and its text, with no offline rasterization in between.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450, dpiScale: 1.5)

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())
    Swag.require(view.pageCount() == 2 and view.pageIndex == 0)
    Swag.require(view.zoomMode == .FitPage and view.pageLayout == .Continuous)

    settlePdfView(ref host, view)
    let frame = host.render()
    Swag.require(frame.isValid())
    let evidence = countPageEvidence(ref frame)
    Swag.require(evidence.paper > 10_000)
    Swag.require(evidence.ink > 50)
    Swag.require(not view.reportedPaintError)

    // Actual size is one PDF point per 1/96 logical inch, whatever the display resolution.
    view.actualSize()
    Swag.require(view.zoomMode == .Free)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 96.0_f32 / 72.0, 0.001))

    // Fitting the width uses the whole viewport, so it is never smaller than fitting the page.
    view.zoomToFitWidth()
    let width = view.effectiveZoom()
    view.zoomToFit()
    Swag.require(width >= view.effectiveZoom())
}

// Page marks that cross the paper edge stay inside it when drawn as vectors at low zoom.
#test
{
    let fileName = Testing.tempFilePath("gui-pdfview-page-clip-", ".pdf")
    defer discard catch File.delete(fileName)

    var path: LinePathList
    with let outline = path.newPath()
    {
        .start(1000, 640)
        .lineTo(1400, 640)
        .lineTo(1400, 1040)
        .lineTo(1000, 1040)
        .close()
    }

    var document = Document.create()
    var page     = Page.create(1200, 840)
    page.addPath(path, fillColor: Color.fromArgb(Argb.Red))
    document.addPage(#move page)
    expect document.save(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let view = PdfView.create(ref host.root)
    view.resize(640, 480)
    view.applyLayout()
    expect view.open(fileName)
    view.setZoom(PdfView.ActualSizeZoom * 0.32)
    settlePdfView(ref host, view)

    let frame  = host.render()
    let paper  = view.pageRect(0)
    let origin = view.documentOrigin()
    let corner = view.canvas.localToSurface(Math.Point{origin.x + paper.x + paper.width, origin.y + paper.y + paper.height})
    let x      = cast(s32, corner.x)
    let y      = cast(s32, corner.y)
    Swag.require(frame.pixelColor(x - 8, y - 8).argb == Argb.Red)
    Swag.require(frame.pixelColor(x + 8, y - 8).argb != Argb.Red)
    Swag.require(frame.pixelColor(x - 8, y + 8).argb != Argb.Red)
}

// Magnified pages keep their visible tiles across a scroll, including a tile boundary at HiDPI.
#test
{
    let fileName = Testing.tempFilePath("gui-pdfview-tiles-", ".pdf")
    defer discard catch File.delete(fileName)
    var document = Document.create()
    var page     = Page.create(520, 260)
    var art      = Image.create(4, 4, .BGRA8)
    art.fill(Argb.Red)
    page.addImage(art, 0, 0, 520, 260)
    art.fill(Argb.Blue)
    page.addImage(art, 430, 180, 90, 80)
    document.addPage(#move page)
    expect document.save(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 280, dpiScale: 1.5)
    let view = PdfView.create(ref host.root)
    view.resize(640, 280)
    view.applyLayout()
    expect view.open(fileName)
    view.setZoom(4)
    view.scroll.setScrollPos(420, 20)
    settlePdfView(ref host, view)

    let frame  = host.render()
    let entry  = unwrap view.cache.resident(0)
    let bounds = Math.Rectangle{1024, 0, 1024, 1024}
    let tile   = unwrap entry.tiles.find(bounds)
    let handle = tile.texture.handle
    Swag.require(entry.tiles.count() >= 2)
    Swag.require(entry.textures[0].isValid() and not entry.textures[1].isValid())
    Swag.require(entry.paintIndex.isAvailable())
    var leftTile = entry.paintIndex.selection(0, 0)
    Swag.require(leftTile.count() == 1 and leftTile.take().textureSlot == 0)
    var rightTile = entry.paintIndex.selection(3, 1)
    Swag.require(rightTile.count() == 2)
    Swag.require(rightTile.take().textureSlot == 0 and rightTile.take().textureSlot == 1)
    for x in 140_s32 until 800_s32
    {
        Swag.require(frame.pixelColor(x, 160).argb == Argb.Red)
    }

    view.scroll.setScrollPos(452, 20)
    let moved = host.render()
    Swag.require(moved.pixelColor(500, 160).argb == Argb.Red)
    Swag.require((unwrap entry.tiles.find(bounds)).texture.handle == handle)

    view.setZoom(3)
    host.paint()
    Swag.require((unwrap entry.previousTiles.find(bounds)).texture.handle == handle)
    view.setZoom(4)
    view.scroll.setScrollPos(452, 20)
    let revisited = host.render()
    Swag.require((unwrap entry.tiles.find(bounds)).texture.handle == handle)
    Swag.require(Slice.equals(moved.pixels.toSlice(), revisited.pixels.toSlice()))

    view.scroll.setScrollPos(1664, 720)
    host.paint()
    Swag.require(entry.textures[1].isValid())
    view.zoomToFit()
    host.paint()
    Swag.require(entry.tiles.count() == 0)
}

// Text set in a font the document does not carry draws in a face compiled into the module when
// the machine offers none, which is what every test run sees: a page never fails, and never
// reads differently, for want of an installed font.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)
    Swag.require(not FontFamily.hasSystemFontAccess())

    var reader = expect Reader.open(fileName)
    var page   = expect reader.loadPage(0)
    var image  = expect page.render({scale: 2})
    let shown  = countPageEvidence(ref image)
    Swag.require(shown.paper > 0 and shown.ink > 100)
}

// Zoomed out, the column shows several pages at once: that is what makes it a document rather
// than a stack of independent views.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())

    // Fitted, one whole page stands in the viewport and the next one waits below it.
    Swag.require(view.pageRect(0).height <= view.viewportSize().y)
    Swag.require(view.pageRect(1).y >= view.pageRect(0).bottom())

    view.setZoom(view.effectiveZoom() * 0.4)
    Swag.require(view.visibleRange().first == 0 and view.visibleRange().last == 1)
    settlePdfView(ref host, view)
    Swag.require(view.cache.isResident(0) and view.cache.isResident(1))

    // Both pages are drawn in the same frame, so the ground shows twice the paper one page has.
    let frame    = host.render()
    let evidence = countPageEvidence(ref frame)
    let expected = cast(u64, (view.pageRect(0).width * view.pageRect(0).height))
    Swag.require(evidence.paper > expected + expected / 2)

    // One page at a time is the other reading of the same document, and it keeps the page.
    view.setPageLayout(.Single)
    Swag.require(view.visibleRange().first == 0 and view.visibleRange().last == 0)
    view.showPage(1)
    Swag.require(view.pageIndex == 1 and view.visibleRange().first == 1)
}

// A zoom step is a transform change, so the wheel takes effect immediately: no deferred
// re-rasterization, no timer, and the next frame paints at the new scale.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())
    settlePdfView(ref host, view)

    let fitted = view.effectiveZoom()
    host.mouseWheel({320, 210}, 1, .Control)
    Swag.require(view.zoomMode == .Free)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), fitted * 1.12, 0.001))

    // Only Ctrl alone zooms, as it does for the zoom keys. Shift with it still scrolls across.
    let stepped = view.effectiveZoom()
    host.mouseWheel({320, 210}, 1, .Control | .Shift)
    host.mouseWheel({320, 210}, 1, .Control | .Alt)
    Swag.require(view.effectiveZoom() == stepped)

    // The actual size takes Ctrl alone too, and the fits take their letter alone.
    host.focus(view)
    host.keyPress(.D0, .Control | .Shift)
    host.keyPress(.F, .Shift)
    host.keyPress(.W, .Alt)
    Swag.require(view.zoomMode == .Free and view.effectiveZoom() == stepped)
    host.keyPress(.F)
    Swag.require(view.zoomMode == .FitPage)

    // A deep zoom stays a transform change and still paints the page region under the view.
    view.setZoom(40)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 40.0, 0.001))
    settlePdfView(ref host, view)
    let frame    = host.render()
    let evidence = countPageEvidence(ref frame)
    Swag.require(evidence.paper > 10_000)
    Swag.require(not view.reportedPaintError)

    // The steps stop at the limits, and the view says so before they are taken.
    view.setZoom(PdfView.MaxZoom)
    Swag.require(not view.canZoomIn() and view.canZoomOut())
    view.zoomIn()
    host.mouseWheel({320, 210}, 1, .Control)
    Swag.require(view.effectiveZoom() == PdfView.MaxZoom)
    view.setZoom(0)
    Swag.require(view.effectiveZoom() == PdfView.MinZoom and view.canZoomIn() and not view.canZoomOut())
    view.zoomOut()
    Swag.require(view.effectiveZoom() == PdfView.MinZoom)

    // The plain wheel scrolls the document instead of zooming it, and it glides there: the
    // notch names where the document is heading, and the movement follows.
    view.zoomToFit()
    let before = view.scroll.scrollPosition().y
    host.mouseWheel({320, 210}, -1)
    Swag.require(view.scroll.scrollTarget().y == before + PdfView.WheelScrollStep)

    // A second notch retargets the movement in flight instead of restarting it.
    host.mouseWheel({320, 210}, -1)
    Swag.require(view.scroll.scrollTarget().y == before + 2 * PdfView.WheelScrollStep)
    host.finishAnimations()
    Swag.require(view.scroll.scrollPosition().y == before + 2 * PdfView.WheelScrollStep)
}

// Scrolling is bounded by the document, and reversing at an edge responds on the first notch.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())

    for _ in 32
    {
        host.mouseWheel({320, 210}, 1)
    }

    host.finishAnimations()
    Swag.require(view.scroll.scrollPosition().y == 0)

    // The end of the document is the last page's bottom, not the first page's.
    let limit = Math.max(view.contentSize().y - view.viewportSize().y, 0)
    for _ in 128
    {
        host.mouseWheel({320, 210}, -1)
    }

    host.finishAnimations()
    Swag.require(Math.isEqualEpsilon(view.scroll.scrollPosition().y, limit, 1))
    Swag.require(view.pageIndex == 1)

    let edge = view.scroll.scrollPosition().y
    host.mouseWheel({320, 210}, 1)
    host.finishAnimations()
    Swag.require(view.scroll.scrollPosition().y == edge - PdfView.WheelScrollStep)

    // Scrolling back through the whole document lands on the first page again.
    for _ in 256
    {
        host.mouseWheel({320, 210}, 1)
    }

    host.finishAnimations()
    Swag.require(view.scroll.scrollPosition().y == 0 and view.pageIndex == 0)
}

// The images of a page are uploaded to the renderer once per page and released with the page.
#test
{
    let fileName = pdfViewImageFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())
    settlePdfView(ref host, view)

    let first = view.cache.resident(0)
    Swag.require(first != null and first.hasTextures and first.textures.count == 1)
    Swag.require(first.textures[0].isValid())

    // A second frame reuses the uploaded texture instead of building a new one.
    let handle = first.textures[0].handle
    discard host.render()
    Swag.require(first.textures.count == 1 and first.textures[0].handle == handle)

    // Closing the document releases every texture with the pages that owned them.
    view.close()
    Swag.require(view.cache.pages.isEmpty() and view.pageCount() == 0)
}

// Page navigation keeps the zoom mode, reports the ends, and close releases the content.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())

    var pageChanges = 0
    view.sigPageChanged += func|ref pageChanges|(_)
    {
        pageChanges += 1
    }

    let fitted = view.effectiveZoom()
    view.nextPage()
    Swag.require(view.pageIndex == 1)
    view.nextPage()
    Swag.require(view.pageIndex == 1)
    view.previousPage()
    Swag.require(view.pageIndex == 0)
    view.previousPage()
    Swag.require(view.pageIndex == 0)
    Swag.require(pageChanges == 2)
    Swag.require(view.zoomMode == .FitPage and view.effectiveZoom() == fitted)

    view.close()
    Swag.require(view.pageCount() == 0 and view.contentSize() == Math.Point{})
}

// A reading position names a place on a page and the scale it was read at: restoring it after
// the reader moved, zoomed, or changed the page layout lands on the same point of the same page.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    Swag.require(not view.readingPosition().isValid())
    Swag.require(not view.restoreReadingPosition(view.readingPosition()))
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())

    // A free zoom keeps its scale and the point at the reading corner.
    var moves = 0
    view.sigScrolled += func|ref moves|(_) { moves += 1 }
    view.setZoom(3)
    view.showPosition(1, {40, 60})
    let scrolled = view.scroll.scrollPosition()
    let place    = view.readingPosition()
    Swag.require(place.isValid() and moves > 0)
    Swag.require(place.pageIndex == 1 and place.zoomMode == .Free and place.zoom == 3)
    Swag.require(Math.abs(place.point.x - 40) < 1 and Math.abs(place.point.y - 60) < 1)

    // An invalid captured point is rejected before it can change the view.
    var invalidPlace = place
    invalidPlace.point.x = Swag.F32.NaN
    view.selAnchor       = PdfTextPosition{1, 0}
    view.selCaret        = PdfTextPosition{1, 6}
    view.pendingReveal   = true
    let beforeInvalidRestore = view.scroll.scrollPosition()
    Swag.require(not view.restoreReadingPosition(invalidPlace))
    Swag.require(view.pageIndex == 1 and view.effectiveZoom() == 3)
    Swag.require(view.scroll.scrollPosition() == beforeInvalidRestore and view.pendingReveal)

    view.zoomToFit()
    view.showPage(0)
    Swag.require(view.pendingReveal)
    Swag.require(view.restoreReadingPosition(place))
    Swag.require(not view.pendingReveal and view.hasSelection())
    Swag.require(view.zoomMode == .Free and view.effectiveZoom() == 3)
    Swag.require(Math.abs(view.scroll.scrollPosition().x - scrolled.x) < 1)
    Swag.require(Math.abs(view.scroll.scrollPosition().y - scrolled.y) < 1)

    // The same place is found again when one page is shown at a time.
    view.setPageLayout(.Single)
    view.showPage(0)
    Swag.require(view.restoreReadingPosition(place) and view.pageIndex == 1)
    Swag.require(view.readingPosition().isValid())
    view.setPageLayout(.Continuous)

    // A fitted place restores its fit, not the scale the viewport gave it then.
    view.zoomToFitWidth()
    view.showPage(1)
    let fitted = view.readingPosition()
    view.setZoom(2)
    view.showPage(0)
    Swag.require(view.restoreReadingPosition(fitted))
    Swag.require(view.zoomMode == .FitWidth and view.pageIndex == 1)

    // A place belongs to its document: one naming a page the next document lacks is refused.
    view.close()
    Swag.require(not view.restoreReadingPosition(place))
}

// A temporary single-page layout preserves a reading corner in the gap between two pages.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)
    defer host.shutdown()

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())

    view.setZoom(3)
    let scroll = Math.Point{14, view.pageRect(0).bottom() + 7 - PdfView.PageMargin}
    view.scroll.setScrollPos(scroll)
    let reading = view.readingPosition()

    view.setPageLayout(.Single)
    view.zoomToFit()
    view.showPage(1)
    view.setPageLayout(.Continuous)
    Swag.require(view.restoreReadingPosition(reading))
    Swag.require(view.scroll.scrollPosition() == scroll)
}

// Zoom presets keep the current page and reading corner in either layout.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)
    defer host.shutdown()

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())
    view.setZoom(3)

    for layout in [PdfPageLayout.Continuous, .Single]
    {
        view.setPageLayout(layout)
        view.showPosition(1, {40, 60})
        let original = view.readingPosition()
        Swag.require(original.pageIndex == 1)
        Swag.require(Math.isEqualEpsilon(original.point.x, 40, 0.5) and Math.isEqualEpsilon(original.point.y, 60, 0.5))

        view.setZoom(4)
        let larger = view.readingPosition()
        Swag.require(larger.pageIndex == original.pageIndex and larger.zoom == 4)
        Swag.require(Math.isEqualEpsilon(larger.point.x, original.point.x, 0.5))
        Swag.require(Math.isEqualEpsilon(larger.point.y, original.point.y, 0.5))

        view.setZoom(3)
        let smaller = view.readingPosition()
        Swag.require(smaller.pageIndex == original.pageIndex and smaller.zoom == 3)
        Swag.require(Math.isEqualEpsilon(smaller.point.x, original.point.x, 0.5))
        Swag.require(Math.isEqualEpsilon(smaller.point.y, original.point.y, 0.5))
    }
}

// The reading progress runs from the top of the column to the moment its end is on screen, and
// a document shown whole is at its end.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    Swag.require(view.readingProgress() == 0)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())

    view.setZoom(3)
    view.showPage(0)
    Swag.require(view.readingProgress() == 0)
    view.showPosition(0, {0, 110})
    let midway = view.readingProgress()
    Swag.require(midway > 0 and midway < 1)
    view.showPosition(1, {0, 220})
    Swag.require(view.readingProgress() == 1)

    // Both pages fit the view at this scale: there is nothing left below.
    view.setZoom(0.5)
    Swag.require(view.readingProgress() == 1)
}

// The text index reads a page the way a reader does: lines top to bottom, words separated by
// their gaps, positions and rectangles answering in page space.
#test
{
    var page = Page.create(320, 220)
    page.addText("alpha beta", 40, 40, 20, Color.fromArgb(Argb.Black))
    page.addText("gamma", 40, 80, 20, Color.fromArgb(Argb.Black))

    let index = TextIndex.build(ref page)
    Swag.require(index.text == "alpha beta\ngamma")
    Swag.require(index.runs.count == 2)

    // A point inside the first glyph answers its exact offset.
    let hit = index.positionAt({41, 50})
    Swag.require(hit.distance == 0)
    Swag.require(hit.offset == 0)

    // A point far to the right of a line snaps to that line's end.
    let far = index.positionAt({300, 50})
    Swag.require(far.offset == 10)

    let word = index.wordRangeAt(7)
    Swag.require(index.text.toString()[word.start until word.end] == "beta")

    var rects: Array!{Math.Rectangle}
    index.rangeRects(0, 5, ref rects)
    Swag.require(rects.count == 1)
    Swag.require(rects[0].x >= 39 and rects[0].x <= 41)
    Swag.require(rects[0].y >= 39 and rects[0].y <= 41)
}

// Word gaps still compare neighboring runs when their page positions are negative.
#test
{
    var page = Page.create(320, 220)
    page.addText("alpha", -80, 40, 20, Color.fromArgb(Argb.Black))
    page.addText("beta", -20, 40, 20, Color.fromArgb(Argb.Black))

    let index = TextIndex.build(ref page)
    Swag.require(index.text == "alpha beta")
}

// Labels with overlapping heights can form one long line. Equal columns keep the
// order they had after sorting by vertical position, even on a line that needs partitioning.
#test
{
    var page = Page.create(320, 220)
    for i in 48
    {
        let x = cast(f32, 140 - 40 * (i % 3))
        page.addText("label", x, 40 + cast(f32, i) * 0.125, 20)
    }

    let index = TextIndex.build(ref page)
    Swag.require(index.runs.count == 48)
    for run, i in index.runs
    {
        let expected = 2 - i / 16 + (i % 16) * 3
        Swag.require(run.item == expected)
    }
}

// URI annotations offer a literal preview and an explicit copy. Left click never follows them,
// and hidden annotations remain invisible to the menu.
#test
{
    const Address = "https://example.test/path?x=1&y=%26"
    let fileName = Testing.tempFilePath("gui-pdfview-link-menu-", ".pdf")
    defer discard catch File.delete(fileName)
    var document = Document.create()
    var page     = Page.create(320, 220)
    var links: Array!{PageLink}
    links.add(PageLink{bounds: {80, 40, 130, 22}, kind: .Uri, uri: Address})
    links.add(PageLink{bounds: {80, 75, 130, 22}, kind: .Uri, uri: "https://example.test/a\nb"})
    links.add(PageLink{bounds: {80, 110, 130, 22}, kind: .Uri, uri: "https://example.test/hidden", flags: 0x2})
    page.setLinks(#move links)
    document.addPage(#move page)
    expect document.save(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)
    defer host.shutdown()
    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())
    settlePdfView(ref host, view)

    var activated: bool
    view.sigLocalLinkActivated += func|ref activated|(_, _, _) { activated = true }
    let paper   = pdfPageRectOnScreen(view, 0)
    let scale   = view.effectiveZoom()
    let x       = paper.x + 86 * scale
    let visible = view.canvas.localToSurface(Math.Point{x, paper.y + 46 * scale})
    Clipboard.setString("existing clipboard")
    host.click(visible)
    Swag.require(not activated and view.pageIndex == 0 and Clipboard.getString() == "existing clipboard")

    for y, scenario in [46, 81, 116, 46]
    {
        // A resolved address can be copied from an authenticated document too.
        view.reader.parser.isEncrypted = scenario == 3
        if scenario == 3
        {
            Clipboard.setString("existing clipboard")
        }

        let point = view.canvas.localToSurface(Math.Point{x, paper.y + y * scale})
        var checked: bool
        host.app.sigFrame += func|host = ref host, scenario, ref checked|(_)
        {
            let menu = host.capturedPopupMenu()
            if not menu or checked
            {
                return
            }

            checked = true
            if scenario == 2
            {
                Swag.require(menu.itemAt(0).commandId == PdfView.CtxCopy)
                Swag.require(host.dismissPopupMenu())
                return
            }

            let note   = menu.itemAt(0)
            let action = menu.itemAt(1)
            Swag.require(note.note and note.name.isPlain() and action.commandId == PdfView.CtxCopyAddress)
            if scenario == 0 or scenario == 3
            {
                Swag.require(note.name == Address and not action.disabled)
                Swag.require(host.clickPopupMenuItem(PdfView.CtxCopyAddress))
            }
            else
            {
                Swag.require(note.name == "https://example.test/a%0Ab" and action.disabled)
                Swag.require(host.dismissPopupMenu())
            }
        }

        host.click(point, .Right)
        host.app.sigFrame.clear()
        Swag.require(checked and Clipboard.getString() == Address and view.pageIndex == 0 and not activated)
    }

    view.reader.parser.isEncrypted = false
}

// Selection on the view: a drag over words takes them, a double click takes one word, and the
// clipboard receives what the document shows.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())
    settlePdfView(ref host, view)

    // Page-space (32, 28)-(32+w, 52) holds "PDF viewer"; aim inside it through the fit scale.
    let scale = view.effectiveZoom()
    let page  = pdfPageRectOnScreen(view, 0)

    let dragFrom = view.canvas.localToSurface(Math.Point{page.x + 33 * scale, page.y + 40 * scale})
    let dragTo   = view.canvas.localToSurface(Math.Point{page.x + 300 * scale, page.y + 40 * scale})
    host.drag(dragFrom, dragTo)
    Swag.require(view.hasSelection())
    Swag.require(view.selectedText() == "PDF viewer")
    Swag.require(view.copySelection())
    Swag.require(Clipboard.getString() == "PDF viewer")

    host.doubleClick(dragFrom)
    Swag.require(view.selectedText() == "PDF")

    view.clearSelection()
    Swag.require(not view.hasSelection())
    Swag.require(not view.copySelection())

    view.selectAll()
    Swag.require(view.selectedText() == "PDF viewer")
}

// A selection running past the bottom of a page keeps going on the next one: the column is one
// document, so the copy is what the reader dragged over.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())
    view.setZoom(view.effectiveZoom() * 0.4)
    settlePdfView(ref host, view)

    let scale = view.effectiveZoom()
    let first = pdfPageRectOnScreen(view, 0)
    let last  = pdfPageRectOnScreen(view, 1)
    let start = view.canvas.localToSurface(Math.Point{first.x + 33 * scale, first.y + 40 * scale})
    let end   = view.canvas.localToSurface(Math.Point{last.x + 300 * scale, last.y + 40 * scale})
    host.drag(start, end)
    Swag.require(view.hasSelection())
    Swag.require(view.selectionStart().pageIndex == 0 and view.selectionEnd().pageIndex == 1)
    Swag.require(view.selectedText() == "PDF viewer\nSecond page")
}

// Selecting through an empty page keeps one line feed for each page boundary.
#test
{
    let fileName = pdfViewBlankMiddleFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())
    view.setZoom(0.5)
    settlePdfView(ref host, view)

    let scale  = view.effectiveZoom()
    let first  = pdfPageRectOnScreen(view, 0)
    let third  = pdfPageRectOnScreen(view, 2)
    let start  = view.canvas.localToSurface(Math.Point{first.x + 33 * scale, first.y + 40 * scale})
    let finish = view.canvas.localToSurface(Math.Point{third.x + 300 * scale, third.y + 40 * scale})
    host.drag(start, finish)
    Swag.require(view.selectionStart().pageIndex == 0 and view.selectionEnd().pageIndex == 2)
    Swag.require(view.selectedText() == "A\n\nB")
}

// Search scans forward from the current page, wraps once around the document, and turns the
// match into the visible selection.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())
    settlePdfView(ref host, view)

    Swag.require(view.findText("second"))
    Swag.require(view.pageIndex == 1)
    Swag.require(view.selectedText() == "Second")

    // The same query keeps walking and comes back around to the only match.
    Swag.require(view.findText("second"))
    Swag.require(view.pageIndex == 1)
    Swag.require(view.selectedText() == "Second")

    // A match behind the current page is reached through the wrap.
    Swag.require(view.findText("viewer"))
    Swag.require(view.pageIndex == 0)
    Swag.require(view.selectedText() == "viewer")

    Swag.require(not view.findText("absent"))

    let matches = view.findTextMatches("second")
    Swag.require(matches.count == 1 and matches[0].pageIndex == 1)
    let revealed = view.revealTextMatch(matches[0])
    Swag.require(revealed and view.selectedText() == "Second")
    settlePdfView(ref host, view)
    var matchRect: Math.Rectangle
    Swag.require(view.textMatchRect(matches[0], ref matchRect) and not matchRect.isEmpty())

    var exact: PdfTextSearchOptions
    exact.comparison = .Latin1
    Swag.require(view.findTextMatches("second", exact).isEmpty())

    var words: PdfTextSearchOptions
    words.wholeWord = true
    Swag.require(view.findTextMatches("view", words).isEmpty())

    var expression: PdfTextSearchOptions
    expression.regularExpression = true
    let expressionMatches = view.findTextMatches(#raw "Sec.nd", expression)
    Swag.require(expressionMatches.count == 1 and
                 expressionMatches[0].pageIndex == 1 and
                 expressionMatches[0].byteLength == 6)
    Swag.require(view.findTextMatches("(", expression).isEmpty())

    // The progressive form answers the same matches a page at a time and never waits for one;
    // an invalid expression ends it at once.
    var collected: Array!{PdfTextMatch}
    var page = 0_u64
    Threading.waitUntil("the text of every page", func|view, ref page, ref collected|()->bool => view.collectTextMatches("second", {}, ref page, ref collected))

    Swag.require(page == 2 and
                 collected.count == 1 and
                 collected[0].pageIndex == 1 and
                 collected[0].byteOffset == 0 and
                 collected[0].byteLength == 6)
    page = 0
    collected.clear()
    Swag.require(view.collectTextMatches("(", expression, ref page, ref collected) and collected.isEmpty())
}

// The document's text is extracted on a worker the first time a search asks for it, once per
// document: closing the document stops the worker wherever it is, and the next document starts
// its own extraction.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(guiTestFixturePath("llvm-polly-kernelgen-ncar-2012-slides.pdf"))
    Swag.require(not view.documentText.isStarted())

    var matches: Array!{PdfTextMatch}
    var page = 0_u64
    discard view.collectTextMatches("polly", {}, ref page, ref matches)
    Swag.require(view.documentText.isStarted())
    view.close()
    Swag.require(not view.documentText.isStarted() and view.pageCount() == 0)

    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)
    expect view.open(fileName.toString())
    Swag.require(not view.documentText.isStarted())
    let found = view.findTextMatches("page")
    Swag.require(view.documentText.isStarted() and view.documentText.isComplete())
    Swag.require(found.count == 1 and found[0].pageIndex == 1 and found[0].byteOffset == 7)
    Swag.require(view.findText("viewer") and view.pageIndex == 0 and view.selectedText() == "viewer")

    // Showing another page keeps the extracted text: the second search costs no decode.
    view.showPage(1)
    Swag.require(view.documentText.isStarted())
    Swag.require(view.findTextMatches("PDF").count == 1)

    // Extraction can start without a search, and says when it is done.
    view.close()
    expect view.open(fileName.toString())
    var extracted = 0
    view.sigTextExtracted += func|counter = ref extracted|(_) { deref counter += 1 }
    view.extractText()
    Swag.require(view.documentText.isStarted())
    view.documentText.wait()
    host.runFrames(2)
    let coverage = view.textCoverage()
    Swag.require(extracted == 1 and coverage.complete and coverage.pictures == 0 and coverage.unreadable == 0, Format.toString("% % % %", extracted, coverage.complete, coverage.pictures, coverage.unreadable))
}

// A running page worker keeps the old snapshot while a close and replacement publish a new page.
#test
{
    if not Swag.workerCount()
    {
        return
    }

    var entered, release, finished: Sync.Event
    entered.init()
    release.init()
    finished.init()
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)
    let original = expect File.readAllBytes(fileName)
    let expected = original.toSlice()

    var host: Testing.HeadlessHost
    host.setup(640, 450)
    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName)
    let worker = unwrap view.cache.loader
    worker.loadIndex = 0
    worker.loading   = true
    worker.task.submit(func|worker, ref entered, ref release, ref finished, expected|()
    {
        entered.signal()
        defer finished.signal()
        release.wait()
        let snapshot = worker.source.snapshot.bytes()
        Swag.require(snapshot.count == expected.count and Memory.compare(snapshot.buffer, expected.buffer, expected.count) == 0)
        worker.loadPage = Page.create(12, 12)
    })
    defer release.signal()
    entered.wait()

    view.close()
    Swag.require(worker.task.isPending() and worker.task.isCancelled())
    Swag.require(view.pageCount() == 0 and not view.cache.isLoading())

    var replacement = Document.create()
    var first       = Page.create(180, 95)
    first.addText("Replacement", 18, 12, 14, Color.fromArgb(Argb.Black))
    replacement.addPage(#move first)
    expect replacement.save(fileName)
    expect view.open(fileName)
    release.signal()
    finished.wait()
    worker.task.wait()
    settlePdfView(ref host, view)
    let page = unwrap view.cache.resident(0)
    Swag.require(view.pageCount() == 1 and page.page.width == 180 and page.page.height == 95)
    Swag.require(view.findText("Replacement") and view.selectedText() == "Replacement")
    view.app().runFrame()
    Swag.require(view.app().retiredPdfWorkers.isEmpty())
}

// The context menu reaches the same selection commands the keyboard binds.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())
    settlePdfView(ref host, view)

    host.clickPopupMenuItemWhenShown(PdfView.CtxSelectAll)
    view.showContextMenu({100, 100})
    host.pump()
    Swag.require(view.selectedText() == "PDF viewer")

    host.clickPopupMenuItemWhenShown(PdfView.CtxCopy)
    view.showContextMenu({100, 100})
    host.pump()
    Swag.require(Clipboard.getString() == "PDF viewer")
}

// An explicit reverse drag copies pixels from the open snapshot and confines its rectangle to the page.
#test
{
    let fileName = pdfViewFixture()
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 450)
    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(fileName.toString())
    view.setZoom(1)
    settlePdfView(ref host, view)
    let page  = pdfPageRectOnScreen(view, 0)
    let start = view.canvas.localToSurface(Math.Point{page.x + 180, page.y + 57})
    let end   = view.canvas.localToSurface(Math.Point{page.x - 8, page.y + 15})

    Clipboard.setString("previous")
    Swag.require(view.beginRegionCopy())
    host.mouseDown(start)
    host.keyPress(.Escape)
    host.mouseUp(end)
    Swag.require(not view.regionCopy.active and view.canvas.mouseCapture() != view.canvas)
    Swag.require(Clipboard.getString() == "previous")

    // The copy follows the PDF already visible, even if its file was replaced after opening.
    discard expect File.writeAllText(fileName, "replacement")
    host.clickPopupMenuItemWhenShown(PdfView.CtxCopyRegion)
    view.showContextMenu({100, 100})
    Swag.require(view.regionCopy.active)
    host.drag(start, end)
    view.regionCopy.task.wait()
    host.pump()
    let image = Clipboard.getImage()
    Swag.require(image.isValid() and image.width == 180 and image.height == 42)
    let evidence = countPageEvidence(ref image)
    Swag.require(evidence.ink > 100 and evidence.paper > 100)
    Swag.require(not view.regionCopy.active and not view.regionCopy.task.isDone())
}

// Zooming past a flattening bucket does not make the frame that crosses it flatten the whole
// page: the view keeps drawing at the flattening the page holds and a worker raises it, so the
// frame at the new zoom shows the page, and the finer geometry arrives from the worker.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)

    let view = PdfView.create(ref host.root)
    view.resize(800, 560)
    view.applyLayout()
    expect view.open(guiTestFixturePath("llvm-polly-impact-2011-slides.pdf"))
    settlePdfView(ref host, view)

    // A page is flattened for the scale it will be shown at by the worker that decoded it, so
    // the frame that first shows it neither decodes nor tessellates.
    let entry = view.cache.resident(0)
    Swag.require(entry != null)
    let fitted = entry.preparedScale
    Swag.require(fitted > 0 and not view.preparing)

    // Four times the zoom is two buckets up, so the page does not hold the flattening the frame
    // wants; the frame still paints, and asks for it.
    view.setZoom(view.effectiveZoom() * 4)
    let frame = host.render()
    Swag.require(frame.isValid())
    Swag.require(countPageEvidence(ref frame).paper > 10_000)
    Swag.require(not view.reportedPaintError)
    Swag.require(view.preparingScale > fitted)

    // The worker publishes through the view's own poll, so firing that timer is what adopts it.
    Threading.waitUntil("the preparation of the page", func|ref host, view|()->bool
    {
        host.fireTimers()
        return not view.preparing
    })
    Swag.require(view.cache.resident(0)!.preparedScale > fitted)

    // Zooming back out asks for less than the page holds, so nothing is prepared again.
    let raised = view.cache.resident(0)!.preparedScale
    view.setZoom(view.effectiveZoom() / 8)
    discard host.render()
    Swag.require(not view.preparing and view.cache.resident(0)!.preparedScale == raised)

    // Closing the document stops the worker and releases what it was raising.
    view.close()
    Swag.require(not view.preparing and view.cache.pages.isEmpty())
}
