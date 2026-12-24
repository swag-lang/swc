#global private

using Core, Pixel, Pdf

// Five pages, the third of them a landscape one, each naming itself.
func facingFixture()->String
{
    let fileName = Testing.tempFilePath("gui-pdf-facing-", ".pdf")
    var document = Document.create()
    for index in 5
    {
        var page = index == 2 ? Page.create(400, 200) : Page.create(200, 300)
        page.addText(Format.toString("Page %", index + 1), 20, 20, 24, Color.fromArgb(Argb.Black))
        document.addPage(#move page)
    }

    expect document.save(fileName)
    return fileName
}

// Pages stand two by two against one spine, whatever their sizes, and the last one keeps its side.
#test
{
    let fileName = facingFixture()
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(900, 500)
    let view = PdfView.create(ref host.root)
    view.resize(900, 500)
    view.applyLayout()
    expect view.open(fileName.toString())
    view.setPageLayout(.ContinuousFacing)
    view.setZoom(1)
    Swag.require(view.pageRows.count == 3)

    let spine = view.contentSize().x * 0.5
    Swag.require(view.pageRect(0).right() < spine and view.pageRect(1).x > spine)
    Swag.require(view.pageRect(0).y == view.pageRect(1).y)
    Swag.require(Math.abs(view.pageRect(2).right() - view.pageRect(0).right()) < 0.01)
    Swag.require(Math.abs(view.pageRect(3).x - view.pageRect(1).x) < 0.01)

    // The rows are as tall as their tallest page, and the widest page fits on either side.
    Swag.require(view.pageRect(4).y >= view.pageRect(3).bottom() and view.pageRect(4).right() < spine)
    Swag.require(view.pageRect(2).x >= 0 and view.contentSize().x >= 2 * view.pageRect(2).width)

    // A cover stands on the right, and the pairs follow it.
    view.setCoverPage(true)
    Swag.require(view.pageRows.count == 3 and view.pageRows[0].count == 1)
    Swag.require(view.pageRect(0).x > view.contentSize().x * 0.5)
    Swag.require(view.pageRect(1).y == view.pageRect(2).y and view.pageRect(1).right() < view.pageRect(2).x)
    Swag.require(view.pageRect(3).y == view.pageRect(4).y)

    // A pointer lands on the page it is over, on both sides of the spine.
    view.showPage(1)
    for index in 1_u64 to 2
    {
        let page = pdfPageRectOnScreen(view, index)
        let hit  = view.documentPointAt(page.center())
        Swag.require(hit.pageIndex == index)
        Swag.require(Math.abs(hit.point.x - view.pageSizes[index].x * 0.5) < 0.5)
    }

    // One page has nothing to face.
    var single = Document.create()
    single.addPage(Page.create(200, 300))
    let alone = Testing.tempFilePath("gui-pdf-facing-one-", ".pdf")
    defer discard catch File.delete(alone)
    expect single.save(alone)
    expect view.open(alone.toString())
    Swag.require(view.pageRows.count == 1)
    Swag.require(Math.abs(view.pageRect(0).horzCenter() - view.contentSize().x * 0.5) < 0.01)
}

// Pages turn by spreads, every page of a spread can be the current one, and a spread fits whole.
#test
{
    let fileName = facingFixture()
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(900, 500)
    let view = PdfView.create(ref host.root)
    view.resize(900, 500)
    view.applyLayout()
    expect view.open(fileName.toString())
    view.setPageLayout(.Facing)
    view.setZoomMode(.FitPage)
    Swag.require(view.pageRect(1).right() <= view.viewportSize().x and view.pageRect(1).bottom() <= view.viewportSize().y)

    let range = view.visibleRange()
    Swag.require(range.first == 0 and range.last == 1)
    settlePdfView(ref host, view)
    Swag.require(view.cache.isResident(0) and view.cache.isResident(1))

    view.nextPage()
    Swag.require(view.pageIndex == 2 and view.visibleRange().last == 3)
    view.showPage(3)
    Swag.require(view.pageIndex == 3 and view.visibleRange().first == 2)
    view.nextPage()
    Swag.require(view.pageIndex == 4)
    view.nextPage()
    Swag.require(view.pageIndex == 4)
    view.previousPage()
    Swag.require(view.pageIndex == 2)

    // The scrolled layout names the page asked for while its spread is in view.
    view.setPageLayout(.ContinuousFacing)
    Swag.require(view.pageIndex == 2)
    view.showPage(1)
    Swag.require(view.pageIndex == 1)
    view.nextPage()
    Swag.require(view.pageIndex == 2)

    // Reading positions survive the change of layout and a resize.
    view.setZoom(3)
    Swag.require(view.restoreReadingPosition({pageIndex: 3, point: {30, 80}, zoomMode: .Free, zoom: 3}))
    let position = view.readingPosition()
    Swag.require(position.pageIndex == 3)
    Swag.require(Math.abs(position.point.x - 30) < 0.5 and Math.abs(position.point.y - 80) < 0.5)
    view.resize(700, 400)
    view.applyLayout()
    Swag.require(view.restoreReadingPosition(position))
    Swag.require(view.readingPosition().pageIndex == 3)
}

// A selection runs from one page of a spread to the other, and only the neighborhood is decoded.
#test
{
    let fileName = facingFixture()
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(900, 250)
    let view = PdfView.create(ref host.root)
    view.resize(900, 250)
    view.applyLayout()
    expect view.open(fileName.toString())
    view.setPageLayout(.ContinuousFacing)
    view.setZoom(1)
    settlePdfView(ref host, view)

    // From the first letter of one page to past the last letter of the other.
    var points: [2] Math.Point
    for index in 2_u64
    {
        let page  = pdfPageRectOnScreen(view, index)
        let entry = unwrap view.cache.resident(index)
        entry.ensureTextIndex()
        let run = entry.textIndex.runs[0].rect
        let x   = index == 0 ? run.x + 1 : run.right() + 20
        points[index] = view.canvas.localToSurface(Math.Point{page.x + x, page.y + run.vertCenter()})
    }

    host.drag(points[0], points[1])
    Swag.require(view.selectedText() == "Page 1\nPage 2")
    Swag.require(not view.cache.isResident(4))

    // Both pages of the spread are painted at once.
    let frame = host.render()
    for index in 2_u64
    {
        let page  = pdfPageRectOnScreen(view, index)
        let place = view.canvas.localToSurface(Math.Point{page.right() - 10, page.y + 150})
        let color = frame.pixelColor(cast(s32, place.x), cast(s32, place.y))
        Swag.require(color.r > 250 and color.g > 250 and color.b > 250)
    }
}
