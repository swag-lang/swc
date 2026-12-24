#global private

using Core, Pixel, Pdf

// Three pages of two lines, the middle one shown sideways by the document itself. A dark mark
// stands in the top-left corner of each page as the document shows it.
func rotationFixture()->String
{
    let fileName = Testing.tempFilePath("gui-pdf-rotation-", ".pdf")
    let upright  = "BT /F1 20 Tf 40 240 Td (First line) Tj 0 -30 Td (Second line) Tj ET 0 280 20 20 re f"
    let sideways = "q 0 1 -1 0 400 0 cm BT /F1 20 Tf 40 340 Td (First line) Tj 0 -30 Td (Second line) Tj ET Q 0 0 20 20 re f"

    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "%PDF-1.7\n"))
    addObject(ref bytes, 1, "<< /Type /Catalog /Pages 2 0 R >>")
    addObject(ref bytes, 2, "<< /Type /Pages /Count 3 /Kids [3 0 R 4 0 R 5 0 R] /MediaBox [0 0 400 300] /Resources << /Font << /F1 8 0 R >> >> >>")
    addObject(ref bytes, 3, "<< /Type /Page /Parent 2 0 R /Contents 6 0 R >>")
    addObject(ref bytes, 4, "<< /Type /Page /Parent 2 0 R /Contents 7 0 R /Rotate 90 >>")
    addObject(ref bytes, 5, "<< /Type /Page /Parent 2 0 R /Contents 6 0 R >>")
    addStreamObject(ref bytes, 6, "", cast([..] const u8, upright))
    addStreamObject(ref bytes, 7, "", cast([..] const u8, sideways))
    addObject(ref bytes, 8, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    bytes.add(cast([..] const u8, "trailer\n<< /Root 1 0 R >>\n%%EOF\n"))
    discard expect File.writeAllBytes(fileName, bytes.toSlice())
    return fileName
}

func isDark(image: *const Image, x, y: s32)->bool => image.pixelColor(x, y).r < 60

// A turn is added to the one the document gives a page, whatever that is, and a forked reader
// keeps it.
#test
{
    let fileName = rotationFixture()
    defer discard catch File.delete(fileName)
    var reader = #move expect Reader.open(fileName.toString())
    for turns in 4_u32
    {
        // Counted past a whole turn, as a reader turning the pages again and again does.
        reader.setRotation(turns + 4)
        Swag.require(reader.rotation() == turns)

        var fork = #move expect reader.fork()
        Swag.require(fork.rotation() == turns)
        for index in 2_u64
        {
            // The middle page is 300 by 400 once the document has turned it.
            let sideways = (index == 1) != (turns & 1 != 0)
            let expected = sideways ? Math.Point{300, 400} : Math.Point{400, 300}
            let size     = expect reader.pageSize(index)
            Swag.require(size == expected)

            var page = #move expect fork.loadPage(index)
            Swag.require(Math.Point{page.width, page.height} == expected)

            let image  = expect page.render({scale: 1})
            let right  = image.width - 10
            let bottom = image.height - 10
            Swag.require(isDark(ref image, 10, 10) == (turns == 0))
            Swag.require(isDark(ref image, right, 10) == (turns == 1))
            Swag.require(isDark(ref image, right, bottom) == (turns == 2))
            Swag.require(isDark(ref image, 10, bottom) == (turns == 3))
        }
    }
}

// A page reads the same whichever way it is turned, and a range covers the same words.
#test
{
    let fileName = rotationFixture()
    defer discard catch File.delete(fileName)
    var reader = #move expect Reader.open(fileName.toString())

    let upright  = #move expect reader.loadPage(0)
    let expected = TextIndex.build(ref upright)
    Swag.require(expected.text == "First line\nSecond line")

    var bounds: Array!{Math.Rectangle}
    expected.rangeRects(11, 17, ref bounds)
    Swag.require(bounds.count == 1)

    for turns in 1_u32 until 4
    {
        reader.setRotation(turns)
        let page  = #move expect reader.loadPage(0)
        let index = TextIndex.build(ref page)
        Swag.require(index.text == expected.text)

        var turned: Array!{Math.Rectangle}
        index.rangeRects(11, 17, ref turned)
        Swag.require(turned.count == 1)

        let place = turnedPageRect(bounds[0], {400, 300}, turns)
        Swag.require(Math.abs(turned[0].x - place.x) < 0.1 and Math.abs(turned[0].y - place.y) < 0.1)
        Swag.require(Math.abs(turned[0].width - place.width) < 0.1 and Math.abs(turned[0].height - place.height) < 0.1)

        // A pointer over the word finds it.
        let hit = index.positionAt(turned[0].center())
        Swag.require(hit.distance == 0 and hit.offset > 11 and hit.offset < 17)
    }

    // A page whose content is written sideways reads as lines too.
    reader.setRotation(1)
    let sideways = #move expect reader.loadPage(1)
    Swag.require(TextIndex.build(ref sideways).text == expected.text)
}

// Turning the view keeps the page, the place in the middle of the viewport, the selection and
// the reading position, and leaves the document's own coordinates to callers.
#test
{
    let fileName = rotationFixture()
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(360, 300)
    let view = PdfView.create(ref host.root)
    view.resize(360, 300)
    view.applyLayout()
    expect view.open(fileName.toString())
    view.setZoom(2)

    let position = PdfReadingPosition{pageIndex: 2, point: {60, 50}, zoomMode: .Free, zoom: 2}
    Swag.require(view.restoreReadingPosition(position))
    settlePdfView(ref host, view)
    view.showPage(2)
    view.selectAll()
    Swag.require(view.selectedText() == "First line\nSecond line")
    Swag.require(view.restoreReadingPosition(position))

    let port   = view.viewportSize()
    let center = Math.Point{port.x * 0.5, port.y * 0.5}
    let before = view.documentPointAt(center)
    let place  = view.documentPoint(before.pageIndex, before.point)
    for turns in 1_u32 to 4
    {
        view.rotateRight()
        Swag.require(view.rotation == turns % 4)
        settlePdfView(ref host, view)

        let hit = view.documentPointAt(center)
        Swag.require(hit.pageIndex == 2 and view.pageIndex == 2)
        let now = view.documentPoint(hit.pageIndex, hit.point)
        Swag.require(Math.abs(now.x - place.x) < 1 and Math.abs(now.y - place.y) < 1)
        Swag.require(view.selectedText() == "First line\nSecond line")
    }

    view.rotateLeft()
    Swag.require(view.rotation == 3)
    let size = view.pageSizes[0]
    Swag.require(size == Math.Point{300, 400})

    // A destination names a place of the document, and is shown where the turned page has it.
    view.showPosition(0, {300, 200})
    let shown  = view.pageRect(0)
    let scale  = view.effectiveZoom()
    let target = view.displayedPoint(0, {300, 200})
    let origin = view.documentOrigin()
    let onView = Math.Point{origin.x + shown.x + target.x * scale, origin.y + shown.y + target.y * scale}
    Swag.require(view.canvas.clientRect().contains(onView))

    // A position saved from the turned view comes back to the same place.
    let saved = view.readingPosition()
    view.showPage(2)
    Swag.require(view.restoreReadingPosition(saved))
    let back = view.readingPosition()
    Swag.require(back.pageIndex == saved.pageIndex)
    Swag.require(Math.abs(back.point.x - saved.point.x) < 0.5 and Math.abs(back.point.y - saved.point.y) < 0.5)

    // A search still finds and frames the word on the turned page.
    let matches = view.findTextMatches("Second")
    Swag.require(matches.count == 3)
    settlePdfView(ref host, view)
    Swag.require(view.revealTextMatch(matches[0]))
    var rect: Math.Rectangle
    Swag.require(view.textMatchRect(matches[0], ref rect) and rect.height > rect.width)

    // Closing the document forgets the turn.
    view.close()
    Swag.require(view.rotation == 0)
    view.rotateRight()
    Swag.require(view.rotation == 0)
}
