#global private

using Core, Gui, Pixel, Viewers

func rightToLeftEpub()->String
{
    const Container = """<?xml version="1.0"?><container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"""
    const Package   = """<package><metadata/><manifest><item id="one" href="one.xhtml" media-type="application/xhtml+xml"/></manifest><spine page-progression-direction="rtl"><itemref idref="one"/></spine></package>"""
    var chapter: String = "<html><body>"
    for index in 30
    {
        chapter += Format.toString("<p>Paragraph %. A little air makes the chapter pleasant to read.</p>", index)
    }

    chapter += "</body></html>"
    let bytes = storedZipBytes([{name: "mimetype", bytes: cast([..] const u8, "application/epub+zip")},
                                {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
                                {name: "book.opf", bytes: cast([..] const u8, Package)},
                                {name: "one.xhtml", bytes: chapter.toSlice()}])
    let fileName = Testing.tempFilePath("scope-epub-rtl-", ".epub")
    expect File.writeAllBytes(fileName, bytes.toSlice())
    return fileName
}

func epubStagePoint(panel: *Epub.Panel, x: f32)->Math.Point
{
    let rect = panel.surfaceRect()
    var pt   = Math.Point{rect.x + x, rect.vertCenter()}
    panel.surface!.surfaceToScreen(ref pt)
    return pt
}

// An authored white chapter keeps its paper when the caption changes to the selected dark theme.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("epub/christmas-carol.epub"), false)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    panel.showChapter(2)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.view!.authoredCanvasBackground().argb == Argb.White)

    let dark  = ThemeColors.encrePalette().ground
    let light = ThemeColors.papierPalette().ground
    var frame = host.renderSettled(ref host.surfaceWnd)
    Swag.require(frame.pixelColor(60, 8) == dark)

    window.applyTheme(cast(u32, AppearanceTheme.Document))
    frame = host.renderSettled(ref host.surfaceWnd)
    Swag.require(frame.pixelColor(60, 8) == light)

    host.activateOptionRowWhenShown(Gui.strings().appearance_Theme)
    host.thenActivateOptionRow(Gui.strings().appearance_Dark)
    window.appearanceButton.showOptions(window.windowMenuCaptionButton.button)
    Swag.require(host.autoHandled and host.app.appearance == .Dark)
    frame = host.renderSettled(ref host.surfaceWnd)
    Swag.require(frame.pixelColor(60, 8) == dark)
    let page = panel.view.surfaceRect()
    Swag.require(frame.pixelColor(cast(s32, page.x) + 3, cast(s32, page.y) + 3).argb == Argb.White)
    window.sendCommandEvent(ViewerCommands.Outline)
    frame = host.renderSettled(ref host.surfaceWnd)
    let seam = window.documentHost.surfaceRect()
    for offset in [-4, -1, 1, 3]
    {
        Swag.require(frame.pixelColor(cast(s32, seam.x) + offset, cast(s32, seam.vertCenter())).argb == Argb.White)
    }

    let rows = panel.outline.list.themeColors()
    Swag.require(rows.listItem_Text.contrastRatio(panel.canvasColor) >= 4.5)
    window.sendCommandEvent(ViewerCommands.Outline)
    Swag.require(panel.themeColors().view_Bk == host.theme.colors.view_Bk)
}

// Reading measure and zoom retain the current passage without losing the search highlight.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), false, 1040, 720)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    Swag.require(panel.view != null)
    Swag.require(panel.view.findText("Paragraph 15."))
    var before: Math.Rectangle
    Swag.require(panel.view.searchMatchRect(ref before))
    panel.setReadingColumn(.Compact)
    panel.setZoom(150)
    Swag.require(panel.view.documentStyle.maxContentWidth == 520 and panel.view.documentStyle.bodyFontSize == 27)
    var after: Math.Rectangle
    Swag.require(panel.view.searchMatchRect(ref after))
    let frame = panel.view.surfaceRect()
    Swag.require(after.y >= frame.y - 1 and after.bottom() <= frame.bottom() + 1, Format.toString("before %, after %, frame %", before, after, frame))
    Swag.require(panel.chapter == 0 and panel.view.readingPosition().isValid())
    panel.setReadingColumn(.Wide)
    Swag.require(panel.view.documentStyle.maxContentWidth == 900)
    Swag.require(panel.view.searchMatchRect(ref after) and after.y >= frame.y - 1 and after.y < frame.bottom())
}

// The selected book measure and type scale follow chapter turns and French command resources.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), true)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    panel.setReadingColumn(.Wide)
    panel.setZoom(125)
    panel.showChapter(1)
    Swag.require(panel.view != null)
    Swag.require(panel.view.documentStyle.maxContentWidth == 900 and panel.view.documentStyle.bodyFontSize == 23)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    Swag.require(Epub.texts().ui_CompactColumn == "Colonne de lecture étroite")
    Swag.require(Epub.texts().ui_WideColumn == "Colonne de lecture large")
}

// Ctrl and the wheel step the zoom of a book, as they step the zoom of every other reading viewer.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), false, 1040, 720)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    Swag.require(panel.view != null)
    panel.setZoom(100)
    host.mouseWheel(panel.view.surfaceRect().center(), 120, .Control)
    Swag.require(panel.zoomPercent == 125)
    host.mouseWheel(panel.view.surfaceRect().center(), -120, .Control)
    host.mouseWheel(panel.view.surfaceRect().center(), -120, .Control)
    Swag.require(panel.zoomPercent == 75)
    host.mouseWheel(panel.view.surfaceRect().center(), 120, .Control | .Shift)
    Swag.require(panel.zoomPercent == 75)
}

// Reflowable books can switch to Paged through the lens; its counter and arrows then address pages.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), false, 620, 340)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    Swag.require(not panel.isPaged() and panel.steps.unit == .Chapter and panel.chapter == 0)

    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "EPUB", host.theme)
    panel.describeLens(ref entries)
    var paged: maybe *Lens.Entry
    for ref entry in results.sections[0]!.entries where entry.title == Epub.texts().ui_Paged
    {
        paged = entry
    }

    Swag.require(paged != null and not paged.disabled)
    paged.run!()
    Swag.require(panel.isPaged() and panel.view!.pageCount() > 1 and panel.chapter == 0)
    Swag.require(panel.steps.unit == .Page and
                 panel.steps.ordinal == 0 and
                 panel.steps.totalSteps == panel.view!.pageCount())
    Swag.require(not panel.previousButton.isEnabled() and panel.nextButton.isEnabled())

    panel.turn(1)
    Swag.require(panel.view!.currentPage() == 1 and panel.chapter == 0)
    Swag.require(panel.previousButton.isEnabled())
    panel.selectStep(panel.view.pageCount() - 1)
    Swag.require(panel.view.currentPage() == panel.view.pageCount() - 1)

    panel.setPaged(false)
    Swag.require(not panel.isPaged() and panel.view.pageCount() == 0 and panel.steps.unit == .Chapter)
    panel.turn(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1 and panel.steps.unit == .Chapter)
}

// Paged text locations survive search, landmarks, and TOC visits across spine chapters.
#test
{
    var host: Testing.HeadlessHost
    // The title and first paragraph must share page zero for this round trip.
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), true, 620, 408)
    let panel   = assume cast(*Epub.Panel, window.instances[window.activeChoiceIndex].view)
    let session = ref window.instances[window.activeChoiceIndex]
    Swag.require(not panel.edges.mirrored)
    panel.setPaged(true)
    Swag.require(panel.isPaged() and panel.view!.pageCount() > 2)

    panel.turn(1)
    let originalPage = panel.view!.currentPage()
    var matches: Array!{Viewer.SearchMatch}
    collectViewerMatches(unwrap session.collectMatches, "chapter: Paragraph 0.", ref matches)
    Swag.require(matches.count == 1 and panel.revealSearchMatch(matches[0], "Paragraph 0."))
    Swag.require(panel.view.currentPage() == 0)
    panel.goBack()
    Swag.require(panel.isPaged() and panel.view.currentPage() == originalPage)

    panel.selectContents(2)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1 and panel.isPaged())
    panel.goBack()
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 0 and panel.isPaged() and panel.view.currentPage() == originalPage)

    panel.selectContents(3)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1 and panel.isPaged())
    panel.goBack()
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 0 and panel.isPaged() and panel.view.currentPage() == originalPage)
}

// RTL changes which physical edge advances while page numbers and Next/Previous stay logical.
#test
{
    let fileName = rightToLeftEpub()
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, true, 620, 340)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    Swag.require(panel.book.pageProgressionDirection == .RightToLeft and panel.edges.mirrored)
    panel.setPaged(true)
    let view = unwrap panel.view
    Swag.require(panel.isPaged() and view.pageCount() > 2 and panel.steps.ordinal == 0)

    let reach = panel.edges.reach()
    host.click(epubStagePoint(panel, reach.left * 0.5))
    Swag.require(view.currentPage() == 1 and panel.steps.ordinal == 1)
    host.click(epubStagePoint(panel, panel.surfaceRect().width - reach.right * 0.5))
    Swag.require(view.currentPage() == 0 and panel.steps.ordinal == 0)

    panel.turn(1)
    Swag.require(view.currentPage() == 1 and panel.steps.ordinal == 1)
    panel.turn(-1)
    Swag.require(view.currentPage() == 0 and panel.steps.ordinal == 0)
}
