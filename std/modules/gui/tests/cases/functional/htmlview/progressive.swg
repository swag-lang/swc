#global private

using Core, Pixel

// A document past the size a view completes on a worker, long enough to scroll far.
private func longDocument(paragraphs: u32)->String
{
    var result: String = "<html><head><style>p { margin: 6px } .late { color: rgb(1, 2, 3) }</style></head><body><h1>Opening</h1>"
    for index in paragraphs
    {
        result += Format.toString("<p id='p%'>Paragraph % keeps enough words to need more than one line in a narrow column of text, and names itself again at its end: number %.</p>", index, index, index)
    }

    result += "<h1 id='end'>Closing</h1></body></html>"
    return result
}

// The completed document is the one a view laying it out itself would show.
private func requireSameLayout(view, reference: *HtmlView)
{
    Swag.require(view.layout.boxes.count == reference.layout.boxes.count)
    Swag.require(view.layout.documentHeight == reference.layout.documentHeight)
    for ref box, index in reference.layout.boxes
    {
        Swag.require(view.layout.boxes[index].rect == box.rect)
        Swag.require(view.layout.boxes[index].items.count == box.items.count)
    }
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(500, 400)
    let source    = longDocument(2500)
    let reference = HtmlView.createText(ref host.root, source.toString())
    reference.resize(500, 400)
    reference.applyLayout()

    // The beginning is on screen before the worker has anything to say.
    let view = HtmlView.createText(ref host.root, source.toString(), progressive: true)
    view.resize(500, 400)
    view.applyLayout()
    Swag.require(view.isLoading() and view.headings().count == 1)
    Swag.require(view.layout.boxes.count < reference.layout.boxes.count / 2)
    Swag.require(view.layout.documentHeight > 400)

    // A place asked for before the end of the document exists is reached once it does.
    Swag.require(view.navigateToFragment("#end"))
    var changes = 0_u32
    view.sigDocumentChanged += func|ref changes|(_) { changes += 1 }
    completeHtmlDocument(ref host, view)
    Swag.require(not view.isLoading() and changes >= 1 and view.headings().count == 2)
    Swag.require(view.readingProgress() == 1)
    requireSameLayout(view, reference)

    // A new width leaves the page readable, then follows it at the same passage.
    let height = view.layout.documentHeight
    view.scroll.setScrollPos(0, height / 2)
    let passage = view.readingPosition()
    view.resize(320, 400)
    view.applyLayout()
    Swag.require(view.preparation != null and view.layout.documentHeight == height and not view.isLoading())
    completeHtmlDocument(ref host, view)
    reference.resize(320, 400)
    reference.applyLayout()
    requireSameLayout(view, reference)
    Swag.require(view.readingPosition().sourceByteOffset() == passage.sourceByteOffset())

    // A new style supersedes the pass already running, and keeps the passage it is given.
    var style: HtmlStyle
    style.bodyFontSize = 22
    view.resize(400, 400)
    view.applyLayout()
    view.setDocumentStyle(style)
    Swag.require(view.restoreReadingPosition(passage))
    completeHtmlDocument(ref host, view)
    reference.resize(400, 400)
    reference.applyLayout()
    reference.setDocumentStyle(style)
    requireSameLayout(view, reference)
    Swag.require(view.readingPosition().sourceByteOffset() == passage.sourceByteOffset())

    // The layout on screen follows a new theme at once: the one it was made with may be released
    // before the worker has laid the document out again.
    host.theme.setLight()
    host.app.notifyThemeChanged()
    host.notify(.ThemeChanged)
    Swag.require(view.preparation != null and view.layout.theme == view.theme())
    completeHtmlDocument(ref host, view)
    Swag.require(view.layout.theme == view.theme())

    // Replacing the source and destroying the view both drop the pass under way.
    view.setText(source.toString())
    view.setText("<p>short</p>")
    Swag.require(not view.isLoading() and not view.preparation and view.document.textContent(0) == "short")
    view.setText(source.toString())
    Swag.require(view.isLoading())
    view.destroy()
    host.pump()
}

// A file too large for one pass on the interface thread opens on its beginning, then completes.
#test
{
    let fileName = Testing.tempFilePath("gui_html_progressive_", ".html")
    defer discard catch File.delete(fileName)
    let source = longDocument(2500)
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(500, 400)
    let reference = HtmlView.createText(ref host.root, source.toString())
    let view      = HtmlView.createFile(ref host.root, fileName)
    for page in [reference, view]
    {
        page.resize(500, 400)
        page.applyLayout()
    }

    Swag.require(view.isLoading() and view.layout.documentHeight > 400)
    Swag.require(view.revealFileOffset(view.fileSize - 100, ""))
    while not view.sourceDone
    {
        view.streamStep()
    }

    Swag.require(view.isLoading() and view.preparation != null)
    completeHtmlDocument(ref host, view)
    requireSameLayout(view, reference)
    Swag.require(view.readingProgress() == 1)
}

// A beginning produced ahead of the document stays on screen and readable until the whole document replaces it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(500, 400)
    let source    = longDocument(2500)
    let opening   = String.from(source[until Utf8.indexOf(source, "<p id='p60'>")])
    let reference = HtmlView.createText(ref host.root, source.toString())
    let view      = HtmlView.createText(ref host.root, "", progressive: true)
    for page in [reference, view]
    {
        page.resize(500, 400)
        page.applyLayout()
    }

    view.setOpeningText(opening)
    Swag.require(view.isLoading() and view.headings().count == 1 and view.layout.documentHeight > 800)

    // The reader is already further down, and the end is not there yet.
    view.scroll.setScrollPos(0, 500)
    let passage = view.readingPosition()
    let height  = view.layout.documentHeight
    var changes = 0_u32
    view.sigDocumentChanged += func|ref changes|(_) { changes += 1 }
    view.completeText(source)
    Swag.require(view.isLoading() and
                 view.layout.documentHeight == height and
                 view.scroll.scrollPosition().y == 500)
    completeHtmlDocument(ref host, view)
    Swag.require(not view.isLoading() and view.headings().count == 2)

    // It was laid out in the width it is shown in, so one pass was enough.
    Swag.require(changes == 1)
    Swag.require(view.scroll.scrollPosition().y == 500 and view.readingPosition().sourceByteOffset() == passage.sourceByteOffset())
    requireSameLayout(view, reference)

    // A destination past the beginning waits for the whole document.
    view.setOpeningText(opening)
    Swag.require(view.isLoading() and view.scroll.scrollPosition().y == 0)
    Swag.require(view.navigateToFragment("#end"))
    view.completeText(source)
    completeHtmlDocument(ref host, view)
    Swag.require(view.readingProgress() == 1)

    // The view can go away while the whole document is laid out.
    view.setOpeningText(opening)
    view.completeText(source)
    view.destroy()
    host.pump()
}

// A document short enough to lay out at once replaces its beginning in the same call.
#test
{
    var host: Testing.HeadlessHost
    host.setup(500, 400)
    let source  = longDocument(200)
    let opening = String.from(source[until Utf8.indexOf(source, "<p id='p60'>")])
    let view    = HtmlView.createText(ref host.root, "", progressive: true)
    view.resize(500, 400)
    view.applyLayout()
    view.setOpeningText(opening)
    view.scroll.setScrollPos(0, 500)
    let passage = view.readingPosition()
    view.completeText(source)
    Swag.require(not view.isLoading() and view.headings().count == 2)
    Swag.require(view.scroll.scrollPosition().y == 500 and view.readingPosition().sourceByteOffset() == passage.sourceByteOffset())

    // Without a beginning on screen, the document is a new one.
    view.completeText("<p>short</p>")
    Swag.require(not view.isLoading() and
                 view.document.textContent(0) == "short" and
                 view.scroll.scrollPosition().y == 0)
}
