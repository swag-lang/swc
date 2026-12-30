#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

// Every reader shares its canvas with the outline, including the area used to resize it.
#test
{
    for file, index in ["md/comprehensive.md", "html/page.html", "epub/sample.epub", "odt/sample.odt", "docx/sample.docx",
                        "ipynb/field-notes.ipynb", "pdf/document-outline.pdf", "pptx/geometry.pptx", "xlsx/sample.xlsx"]
    {
        var host: HeadlessHost
        let workspace = testWorkspace(ref host, light: index % 2 == 0)
        defer host.shutdown()
        let window = workspace.primary
        window.openFile(scopeTestFixturePath(file), remember: false)
        completeQueuedViewerFile(ref host, window)
        window.sendCommandEvent(ViewerCommands.Outline)
        let lane    = unwrap window.currentSidePanelHost
        let outline = unwrap lane.childById("scope.outline")
        Swag.require(lane.isVisible() and not (outline.parent is FloatingPanel), file)
        let page = window.documentHost.surfaceRect()
        let grip = Math.Point{page.x - 2, page.vertCenter()}
        host.moveMouse(grip)
        let image  = host.renderSettled(ref host.surfaceWnd)
        let review = Env.variable("SWAG_SCOPE_REVIEW")
        if not review.isEmpty()
        {
            expect image.save(Path.combine(review, Format.toString("outline-%.png", file)))
        }

        let ground = window.currentView!.themeColors().view_Bk
        Swag.require(image.pixelColor(cast(s32, grip.x), cast(s32, grip.y)) == ground, file)
        Swag.require(image.pixelColor(cast(s32, lane.surfaceRect().x + 3), cast(s32, grip.y)) == ground, file)
        host.drag(grip, {grip.x + 32, grip.y})
        Swag.require(window.documentHost.surfaceRect().x > page.x, file)
        if window.currentView is Viewers.PdfDocument.Panel as book
        {
            Swag.require(not book.gallery.isVisible())
            let heading = book.outline!.headings[1]
            window.lens.open(Format.toString(">%", heading.title))
            var found: bool
            for section in window.lens.results.sections where section
            {
                for ref entry in section.entries where entry.commandId() == OutlineHeadingCommand
                {
                    if entry.title == heading.title
                    {
                        Swag.require(not entry.run and entry.arguments.count == 1)
                        found = true
                    }
                }
            }

            Swag.require(found)
            window.lens.close()
            window.sendCommandEvent(OutlineHeadingCommand, ["target:", Format.toString("%", heading.sourceOffset).toString()])
            window.sendCommandEvent(ViewerCommands.Outline)
            Swag.require(not book.gallery.isVisible() and book.pdfView.pageIndex == 1)
        }

        if window.currentView is Viewers.Pptx.Panel as deck
        {
            Swag.require(not deck.gallery.isVisible())
            deck.showSlide(1)
            window.sendCommandEvent(ViewerCommands.Outline)
            Swag.require(not deck.gallery.isVisible() and deck.slide == 1)
        }
    }
}

// Heading whitespace is normalized as Unicode, without consuming UTF-8 continuation bytes.
#test
{
    let fileName = Testing.tempFilePath("scope-outline-unicode-", ".md")
    let title    = "Guide \u00E0 \u00C5ngstr\u00F6m \u0120 \u0145 \u4E20 \U0001F680"
    discard expect File.writeAllBytes(fileName, Format.toString("# %\n", title))
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    host.setup(640, 360)
    var session = openTestViewer(MarkdownText.viewerPlugin(), ref host.root, fileName)
    let zoom    = assume cast(*MarkdownText.ZoomButton, session.info!.children[0])
    let outline = unwrap zoom.outline
    outline.startMarkdown()
    completeViewerBackgroundLoad(ref host, ref outline.load)
    Swag.require(outline.rows.count == 1)
    Swag.require(outline.headings[0].title == title)
    Swag.require(outline.rows[0].items[0]!.name == title)
    Swag.require(not outline.rows[0].items[0]!.name.isPlain())

    outline.add(" \t\r\n\u00A0\u2003First\t\r\n\u00A0\u2003second \t\u00A0", 2, 1)
    Swag.require(outline.rows[1].items[0]!.name == "First second")
    outline.add(" \t\r\n\u00A0\u2003", 2, 2)
    Swag.require(outline.rows[2].items[0]!.name == "")

    let literal = "<b>Literal</b> <a>address</a> &amp; <span class=\"p1\">ink</span>"
    outline.add(literal, 4, 3)
    Swag.require(outline.rows[3].items[0]!.name == literal)
    Swag.require(outline.rows[3].items[0]!.name.isPlain())
    Swag.require(outline.rows[3].level == 3)
}

#test
{
    let fileName = Testing.tempFilePath("scope-outline-", ".html")
    discard expect File.writeAllBytes(fileName, "<html><body><h1>Guide</h1><div style='height:800px'></div><h3>Details</h3><div style='height:800px'></div></body></html>")
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    host.setup(640, 360)
    var session = openTestViewer(Html.viewerPlugin(), ref host.root, fileName)
    let view    = assume cast(*Html.Panel, session.view)
    defer view.setZoom(100)
    completeLoading(ref host, "the html outline to load", func|ref session|()->bool => session.isLoading!())

    let outline = assume cast(*DocumentOutline, session.sidePanel!.children[0])
    Swag.require(outline.rows.count == 2 and outline.rows[0].level == 0 and outline.rows[1].level == 2)
    outline.list.selectLine(1)
    let scroll = assume cast(*ScrollWnd, view.view.children[0])
    Swag.require(scroll.scrollPosition().y > 700)
    view.setZoom(150)
    Swag.require(outline.rows.count == 2 and outline.list.selectedLine() == outline.rows[1])
    outline.list.selectLine(0)

    // The heading stands below its own margin.
    Swag.require(scroll.scrollPosition().y < 40)
}

// A long outline remains reachable with the wheel after the panel itself fills its viewport.
#test
{
    let fileName = Testing.tempFilePath("scope-outline-scroll-", ".md")
    var source: String
    for index in 40
    {
        source += Format.toString("# Section %\n\n", index)
    }

    discard expect File.writeAllBytes(fileName, source.toString())
    defer discard catch File.delete(fileName)

    var host: HeadlessHost
    let workspace = testWorkspace(ref host, width: 880, height: 560)
    defer host.shutdown()
    workspace.openScene([fileName, scopeTestFixturePath("cpp/sample.cpp")], .SideBySide)
    openViews(ref host, workspace)
    let window = workspace.primary

    let zoom    = assume cast(*MarkdownText.ZoomButton, window.currentInfo!.children[0])
    let outline = unwrap zoom.outline
    outline.startMarkdown()
    completeViewerBackgroundLoad(ref host, ref outline.load)
    outline.toggle.setChecked(true)
    outline.toggle.sigCheckedChanged.call(outline.toggle)
    window.applyLayout()

    let scroll = outline.list.scrollWnd
    Swag.require(outline.rows.count == 40)
    Swag.require(scroll.scrollSize.y > scroll.paddedClientRect().height)
    for solo in [false, true]
    {
        if solo
        {
            workspace.closeView(1)
            window.applyTheme(cast(u32, AppearanceTheme.Light))
        }

        scroll.setScrollPos(0, 0)
        let body    = scroll.view.surfaceRect()
        let metrics = scroll.themeMetrics()
        let thumb   = Math.Point{body.right() + metrics.scrollBar_HitSize - metrics.scrollBar_Size * 0.5, body.y + 12}
        let x       = cast(s32, thumb.x)
        let y       = cast(s32, thumb.y)
        host.moveMouse({4, 4})
        let rest = host.renderSettled(ref host.surfaceWnd).pixelColor(x, y)
        host.moveMouse(body.center())
        Swag.require(host.renderSettled(ref host.surfaceWnd).pixelColor(x, y) == rest)
        host.moveMouse(thumb)
        Swag.require(host.renderSettled(ref host.surfaceWnd).pixelColor(x, y) != rest)
        host.moveMouse(body.center())
        Swag.require(host.renderSettled(ref host.surfaceWnd).pixelColor(x, y) == rest)
        host.mouseWheel(body.center(), -120)
        Swag.require(scroll.scrollTarget().y > 0)
    }
}

// Its caption glyph and shortcut open the same panel while focus is inside the outline.
#test
{
    let fileName = Testing.tempFilePath("scope-outline-action-", ".md")
    discard expect File.writeAllBytes(fileName, "# Guide\n\n## Last section\n\nDone.\n")
    defer discard catch File.delete(fileName)

    var host: HeadlessHost
    host.setup(880, 560)
    shipFrame(ref host)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    window.applyLayout()

    let outline = unwrap (assume cast(*MarkdownText.ZoomButton, window.currentInfo!.children[0])).outline
    let caption = unwrap window.readingLine.outline
    Swag.require(caption.isLocallyVisible() and caption.icon.isValid() and not caption.isChecked)
    Swag.require(window.currentSidePanelButton!.id == OutlineToggleId)
    Swag.require(caption.surfaceRect().y >= window.readingLine.surfaceRect().y)

    caption.sigPressed.call(cast(*Button, caption))
    host.pumpPostedEvents()
    Swag.require(caption.isChecked and caption.checkIndicator == .Frame)
    Swag.require(outline.toggle.isChecked and window.mainSplitter.isPaneVisible(ViewerWindow.LeftPanelIndex))
    Swag.require(window.mainSplitter.items[ViewerWindow.LeftPanelIndex]!.view == window.currentSidePanelHost)
    window.sendCommandEvent(ViewerCommands.Information)
    Swag.require(window.infoSheet.isLocallyVisible() and window.mainSplitter.isPaneVisible(ViewerWindow.LeftPanelIndex))
    host.focus(outline.list.listView)
    host.keyPress(.O, Input.KeyModifiers.Control | .Shift)
    Swag.require(not caption.isChecked and
                 not outline.toggle.isChecked and
                 not window.mainSplitter.isPaneVisible(ViewerWindow.LeftPanelIndex))
    caption.sigPressed.call(cast(*Button, caption))
    host.pumpPostedEvents()
    outline.toggle.setChecked(false)
    outline.toggle.sigCheckedChanged.call(outline.toggle)
    Swag.require(not caption.isChecked and not window.mainSplitter.isPaneVisible(ViewerWindow.LeftPanelIndex))
}

#test
{
    var host: HeadlessHost
    host.setup(640, 360)
    let path    = scopeTestFixturePath("pdf/document-outline.pdf")
    var session = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, path)
    let view    = assume cast(*PdfDocument.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    let outline = unwrap view.outline
    Swag.require(outline.rows.count == 4 and outline.rows[1].level == 1 and not outline.rows[0].canExpand())
    view.pdfView.setZoom(1)
    outline.list.selectLine(1)
    Swag.require(view.pdfView.pageIndex == 1)
    outline.list.selectLine(0)
    Swag.require(view.pdfView.pageIndex == 0)
    outline.list.selectLine(3)
    Swag.require(view.pdfView.pageIndex == 0)
}

// The glyph of the bottom line is pressed exactly while the outline is open: after a click, while
// nothing happens, and once the file was read again.
#test
{
    for file in ["md/comprehensive.md", "html/page.html", "epub/sample.epub", "odt/sample.odt", "docx/sample.docx",
                 "ipynb/field-notes.ipynb", "pdf/document-outline.pdf", "pptx/geometry.pptx", "xlsx/sample.xlsx"]
    {
        var host: HeadlessHost
        let workspace = testWorkspace(ref host)
        defer host.shutdown()
        let window = workspace.primary
        window.openFile(scopeTestFixturePath(file), remember: false)
        completeQueuedViewerFile(ref host, window)
        let glyph = unwrap window.readingLine.outline
        for open in [true, false, true]
        {
            host.clickWnd(glyph)
            Swag.check(outlineIsOpen(window) == open, file)
            Swag.check(glyph.isChecked == open, file)
        }

        host.moveMouse({4, 4})
        let area  = glyph.surfaceRect()
        let image = host.renderSettled(ref host.surfaceWnd)
        let rest  = image.pixelColor(cast(s32, area.horzCenter()), cast(s32, area.y + 1))
        for _ in 30
        {
            Threading.Thread.sleep(10_ms)
            host.fireTimer(window.fileWatchTimer)
            window.layoutFileInfo()
            host.pump()
            Swag.check(glyph.isChecked and
                       glyph.isLocallyVisible() and
                       glyph.isEnabled() and
                       glyph.surfaceRect() == area,
                       file)
        }

        let later = host.renderSettled(ref host.surfaceWnd)
        Swag.check(later.pixelColor(cast(s32, area.horzCenter()), cast(s32, area.y + 1)) == rest, file)

        window.reloadCurrentFile()
        completeQueuedViewerFile(ref host, window)

        // The reading comes back after the first frame of the document.
        discard host.renderSettled(ref host.surfaceWnd)
        Threading.waitUntil("the document to be read again", func|ref host, window|()->bool => advanceViewerLoading(ref host, window))
        completeReadingRestore(ref host, window)
        Swag.check(outlineIsOpen(window), file)
        Swag.check(glyph.isChecked, file)
    }
}

private func outlineIsOpen(window: *ViewerWindow)->bool
{
    return window.mainSplitter.isPaneVisible(ViewerWindow.LeftPanelIndex) and
           (window.currentSidePanelHost?.isVisible() orelse false)
}
