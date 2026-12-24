#global private

using Core, Gui, Viewers

// Saves a PDF of `pages` empty pages in `fileName`, or in a temporary file.
func resumePdf(pages: u32, name: string = "")->String
{
    let fileName = name.count ? String.from(name) : Testing.tempFilePath("scope-resume-", ".pdf")
    var document = Pdf.Document.create()
    for pages
    {
        var page = Pdf.Page.create(320, 220)
        document.addPage(#move page)
    }

    expect document.save(fileName)
    return fileName
}

// Saves a small EPUB whose second chapter has only a tall image, for resume fallback coverage.
func resumeImageOnlyEpub()->String
{
    const Container    = """<?xml version="1.0"?>
<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"""
    const Package      = """<package><metadata/><manifest>
<item id="text" href="text.xhtml" media-type="application/xhtml+xml"/>
<item id="image" href="image.xhtml" media-type="application/xhtml+xml"/>
<item id="art" href="art.svg" media-type="image/svg+xml"/>
</manifest><spine><itemref idref="text"/><itemref idref="image"/></spine></package>"""
    const TextChapter  = "<html><body>First chapter.</body></html>"
    const ImageChapter = "<html><body><img src=\"art.svg\"/></body></html>"
    const Art          = """<svg xmlns="http://www.w3.org/2000/svg" width="800" height="1800" viewBox="0 0 800 1800"><rect width="800" height="1800" fill="#777"/></svg>"""
    let bytes = storedZipBytes([{name: "mimetype", bytes: cast([..] const u8, "application/epub+zip")},
                                {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
                                {name: "book.opf", bytes: cast([..] const u8, Package)},
                                {name: "text.xhtml", bytes: cast([..] const u8, TextChapter)},
                                {name: "image.xhtml", bytes: cast([..] const u8, ImageChapter)},
                                {name: "art.svg", bytes: cast([..] const u8, Art)}])
    let fileName = Testing.tempFilePath("scope-resume-image-only-", ".epub")
    expect File.writeAllBytes(fileName, bytes.toSlice())
    return fileName
}

// Lets the window retire its viewer and show the home again.
func completeHome(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    for 64 where not window.home.isLocallyVisible()
    {
        Swag.drainWork()
        host.pump()
        if window.startupTimer
        {
            host.fireTimer(window.startupTimer)
        }
    }

    Swag.require(window.home.isLocallyVisible())
}

// A document left in its middle keeps where it was left; the home names it and its action takes
// the document up again there. Read through, it keeps nothing.
#test
{
    let fileName = resumePdf(4)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.systemPlaces.clear()
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let opened = String.from(window.currentFile)
    assume cast(*PdfDocument.Panel, window.currentView).pdfView.showPage(2)

    window.closeFile()
    completeHome(ref host, window)
    let point = window.resumePoint(opened)
    Swag.require(point != null and point.page == 2 and point.pages == 4 and point.length == 0)
    Swag.require(point.positionText() == Format.toString(appStrings().home_ResumePage, 3, 4))
    Swag.require(point.shortText() == "p. 3 / 4")
    Swag.require(window.home.isLocallyVisible() and window.home.rows.count == 1)
    Swag.require(point.positionText() == window.home.resumeButton.text())
    Swag.require(window.home.resumeButton.isLocallyVisible() and window.home.restartButton.isLocallyVisible())

    // The card's action opens the document at the page it was left at.
    window.home.openRow(0)
    completeQueuedViewerFile(ref host, window)
    for 64 where window.readingState.restoring
    {
        host.fireTimer(window.fileWatchTimer)
    }

    let view = assume cast(*PdfDocument.Panel, window.currentView).pdfView
    Swag.require(view.pageIndex == 2)

    // Read to its last page, the document has nothing left to take up again.
    view.showPage(3)
    window.closeFile()
    completeHome(ref host, window)
    Swag.require(window.resumePoint(opened) == null)
    Swag.require(window.home.resumeButton.text() == appStrings().home_Open)
    Swag.require(not window.home.restartButton.isLocallyVisible())
}

// A saved PDF location identifies the page and the point within it at a different fitted scale.
#test
{
    let fileName = resumePdf(5)
    defer discard catch File.delete(fileName)
    var position: PdfReadingPosition
    var scale:    f32
    var saved:    String
    scope
    {
        var host: Testing.HeadlessHost
        host.setup(960, 520)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.systemPlaces.clear()
        window.openFile(fileName)
        completeQueuedViewerFile(ref host, window)

        let original = assume cast(*PdfDocument.Panel, window.currentView).pdfView
        original.zoomToFitWidth()
        original.showPosition(2, {0, 55})
        position = original.readingPosition()
        scale    = original.effectiveZoom()
        Swag.require(position.pageIndex == 2 and Math.abs(position.point.y - 55) < 1)

        window.captureResume()
        saved = saveViewerState(window)
    }

    var host: Testing.HeadlessHost
    host.setup(720, 520)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    loadViewerState(window, saved.toSlice())
    window.resumeFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let resumed  = assume cast(*PdfDocument.Panel, window.currentView).pdfView
    let restored = resumed.readingPosition()
    Swag.require(not window.readingState.restoring and resumed.zoomMode == .FitWidth)
    Swag.require(Math.abs(resumed.effectiveZoom() - scale) > 0.1)
    Swag.require(restored.pageIndex == position.pageIndex and Math.abs(restored.point.y - position.point.y) < 1)

    // Restore the saved history after replacing the file at the same path.
    window.closeFile()
    completeHome(ref host, window)
    let replacement = resumePdf(6)
    defer discard catch File.delete(replacement)
    expect File.move(fileName, replacement)
    window.resumePoints.clear()
    loadViewerState(window, saved.toSlice())
    window.resumeFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let replaced = assume cast(*PdfDocument.Panel, window.currentView).pdfView
    Swag.require(replaced.pageCount() == 6 and replaced.readingPosition().pageIndex == 0)
    Swag.require(replaced.zoomMode == .FitPage)
}

// An unchanged comic resumes the saved page and direction at a different viewport size.
// Replacing the archive at the same path discards both, even if its contents are identical.
#test
{
    let fileName    = Testing.tempFilePath("scope-resume-comic-", ".cbz")
    let replacement = Testing.tempFilePath("scope-resume-comic-replacement-", ".cbz")
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(replacement)
    let bytes = expect File.readAllBytes(scopeTestFixturePath("cbz/peppercarrot-ep01.cbz"))
    expect File.writeAllBytes(fileName, bytes.toSlice())
    expect File.writeAllBytes(replacement, bytes.toSlice())

    var saved: String
    scope
    {
        var host: Testing.HeadlessHost
        host.setup(960, 680)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.systemPlaces.clear()
        window.openFile(fileName)
        completeQueuedViewerFile(ref host, window)
        let comic = assume cast(*Comic.Panel, window.currentView)
        Swag.require(comic.activePage == 0 and not comic.rightToLeft)
        comic.toggleReadingDirection()
        comic.turn(1)
        completeQueuedViewerFile(ref host, window)
        window.captureResume()
        let point = unwrap window.resumePoint(fileName)
        Swag.require(point.page == 1 and point.pages == 3 and point.reading.comicRightToLeft)
        Swag.require(point.reading.scrolls.isEmpty() and not point.reading.fileIdentity.isEmpty())
        saved = saveViewerState(window)
    }

    var host: Testing.HeadlessHost
    host.setup(720, 480)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.systemPlaces.clear()
    loadViewerState(window, saved.toSlice())
    let restored = unwrap window.resumePoint(fileName)
    Swag.require(restored.page == 1 and restored.reading.comicRightToLeft)
    window.resumeFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let resumed = assume cast(*Comic.Panel, window.currentView)
    Swag.require(restored.reading.fileIdentity == resumed.book.fileIdentity,
                 Format.toString("resume identity % does not match book identity %", restored.reading.fileIdentity, resumed.book.fileIdentity))
    Swag.require(resumed.activePage == 1, Format.toString("resumed page %", resumed.activePage))
    Swag.require(resumed.rightToLeft, "comic reading direction was not restored")
    Swag.require(resumed.edges.mirrored, "comic page edges were not mirrored")

    window.closeFile()
    completeHome(ref host, window)
    expect File.move(fileName, replacement)
    window.resumeFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let replaced = assume cast(*Comic.Panel, window.currentView)
    Swag.require(replaced.activePage == 0 and not replaced.rightToLeft and not replaced.edges.mirrored)
}

// Start Over opens the file from its start and forgets where it was left; leaving the history
// forgets the point too, and the points survive the saved state of the window.
#test
{
    let fileName = resumePdf(5)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.systemPlaces.clear()
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let opened = String.from(window.currentFile)
    assume cast(*PdfDocument.Panel, window.currentView).pdfView.showPage(1)
    window.closeFile()
    completeHome(ref host, window)
    Swag.require(window.resumePoint(opened) != null)

    let saved = saveViewerState(window)
    window.resumePoints.clear()
    loadViewerState(window, saved.toSlice())
    let loaded = window.resumePoint(opened)
    Swag.require(loaded != null and loaded.page == 1 and loaded.pages == 5 and loaded.reading.viewer == "pdf")

    window.home.restartRow(0)
    Swag.require(window.resumePoint(opened) == null)
    completeQueuedViewerFile(ref host, window)
    Swag.require(assume cast(*PdfDocument.Panel, window.currentView).pdfView.pageIndex == 0)

    assume cast(*PdfDocument.Panel, window.currentView).pdfView.showPage(2)
    window.closeFile()
    completeHome(ref host, window)
    Swag.require(window.resumePoint(opened) != null)
    window.forgetRecent(opened)
    Swag.require(window.resumePoint(opened) == null and window.resumePoints.isEmpty())
}

// An image-only EPUB chapter resumes at its chapter and saved pixel position across serialization.
#test
{
    let fileName = resumeImageOnlyEpub()
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.systemPlaces.clear()
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)

    let panel = assume cast(*Viewers.Epub.Panel, window.currentView)
    panel.showChapter(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.view!.readingOffset() == Swag.U64.Max)

    let scroll     = assume cast(*ScrollWnd, panel.view.children[0])
    let scrollRoom = scroll.scrollSize.y - scroll.view.clientRect().height
    scroll.setScrollPos(0, scrollRoom * 0.5)
    let progress = panel.view.readingProgress()
    Swag.require(progress > 0.4 and progress < 0.6)
    let identity = String.from(panel.fileIdentity)
    let opened   = String.from(window.currentFile)
    window.closeFile()
    completeHome(ref host, window)

    let point = window.resumePoint(opened)
    Swag.require(point != null)
    let captured = point
    Swag.require(captured.reading.epubChapter == 1 and
                 captured.reading.epubSourceOffset == Swag.U64.Max and
                 captured.reading.fileIdentity == identity and
                 captured.reading.hasSavedScroll(),
                 Format.toString("chapter %, offset %, identity %, scroll %",
                                 captured.reading.epubChapter,
                                 captured.reading.epubSourceOffset,
                                 captured.reading.fileIdentity,
                                 captured.reading.hasSavedScroll()))

    var legacyReading = captured.reading
    legacyReading.fileIdentity = legacyViewerFileIdentity(fileName)
    Swag.require(not legacyReading.fileIdentity.isEmpty() and legacyReading.fileIdentity != identity)
    let migrated = legacyReading.validateEpubIdentity(fileName)
    Swag.require(migrated and legacyReading.fileIdentity == identity and legacyReading.epubChapter == 1)

    var staleReading = captured.reading
    staleReading.epubPositionVersion = 1
    staleReading.epubTextOffset      = 42
    staleReading.epubLineFraction    = 0.5
    staleReading.epubPaged           = true
    Swag.require(not staleReading.validateEpubIdentity("/missing-scope-resume.epub"))
    Swag.require(staleReading.epubChapter == Swag.U64.Max and
                 staleReading.epubSourceOffset == Swag.U64.Max and
                 staleReading.epubPositionVersion == 0 and
                 staleReading.epubTextOffset == Swag.U64.Max and
                 not staleReading.epubPaged and
                 not staleReading.hasSavedScroll())

    let saved = saveViewerState(window)
    window.resumePoints.clear()
    loadViewerState(window, saved.toSlice())
    let restored = window.resumePoint(opened)
    Swag.require(restored != null and
                 restored.reading.epubChapter == 1 and
                 restored.reading.epubSourceOffset == Swag.U64.Max and
                 restored.reading.fileIdentity == identity)

    window.home.openRow(0)
    completeQueuedViewerFile(ref host, window)
    for 64 where window.readingState.restoring
    {
        host.fireTimer(window.fileWatchTimer)
    }

    let resumed     = assume cast(*Viewers.Epub.Panel, window.currentView)
    let resumedView = unwrap resumed.view
    Swag.require(resumed.chapter == 1 and resumedView.readingOffset() == Swag.U64.Max)
    Swag.require(Math.abs(resumedView.readingProgress() - progress) < 0.02)
}

// A paged EPUB round-trips its mode and logical location after a width change.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.systemPlaces.clear()
    window.openFile(scopeTestFixturePath("epub/navigation.epub"))
    completeQueuedViewerFile(ref host, window)

    let panel = assume cast(*Viewers.Epub.Panel, window.currentView)
    panel.setPaged(true)
    Swag.require(panel.isPaged() and panel.view!.pageCount() > 2)
    let view = unwrap panel.view
    view.resize(760, 520)
    view.applyLayout()
    Swag.require(view.pageCount() > 2)
    let page = view.pageCount() / 2
    Swag.require(view.showPage(page))
    let progress = view.readingProgress()
    Swag.require(progress > 0.01 and progress < 0.97)

    let opened = String.from(window.currentFile)
    let offset = view.readingOffset()
    Swag.require(offset != Swag.U64.Max)
    window.captureResume()
    let point = window.resumePoint(opened)
    Swag.require(point != null)
    let captured = point
    Swag.require(captured.page == page and captured.pages == view.pageCount())
    Swag.require(Math.abs(captured.progress - progress) < 0.001 and
                 captured.reading.epubSourceOffset == offset and
                 captured.reading.epubPaged and
                 captured.reading.epubPositionVersion == 1 and
                 captured.reading.epubTextOffset != Swag.U64.Max and
                 captured.reading.epubLineFraction >= 0 and
                 captured.reading.epubLineFraction <= 1)
    Swag.require(captured.positionText() == Format.toString(appStrings().home_ResumePage, page + 1, view.pageCount()))

    let textOffset   = captured.reading.epubTextOffset
    let lineFraction = captured.reading.epubLineFraction
    let saved        = saveViewerState(window)
    window.resumePoints.clear()
    loadViewerState(window, saved.toSlice())
    let serialized = window.resumePoint(opened)
    Swag.require(serialized != null and
                 serialized.reading.epubPaged and
                 serialized.reading.epubTextOffset == textOffset and
                 Math.abs(serialized.reading.epubLineFraction - lineFraction) < 0.001)

    view.resize(960, 680)
    view.applyLayout()
    let reflowedPage = view.currentPage()

    window.closeFile()
    completeHome(ref host, window)
    window.home.openRow(0)
    completeQueuedViewerFile(ref host, window)
    for 64 where window.readingState.restoring
    {
        host.fireTimer(window.fileWatchTimer)
    }

    let resumed     = assume cast(*Viewers.Epub.Panel, window.currentView)
    let resumedView = unwrap resumed.view
    Swag.require(resumed.isPaged())
    Swag.require(resumedView.currentPage() == reflowedPage and resumedView.pageCount() > 2)
}

// Reopening Flow restores the same visible text line and its position within the line.
#test
{
    var host: Testing.HeadlessHost
    // The page is as tall as before the pane bar took its line: the position read here depends on it.
    host.setup(960, 716)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.systemPlaces.clear()
    window.openFile(scopeTestFixturePath("epub/navigation.epub"))
    completeQueuedViewerFile(ref host, window)

    let panel  = assume cast(*Viewers.Epub.Panel, window.currentView)
    let view   = unwrap panel.view
    let scroll = assume cast(*ScrollWnd, view.children[0])
    let room   = scroll.scrollSize.y - scroll.view.clientRect().height
    Swag.require(room > 100)
    scroll.setScrollPos(0, room * 0.45)
    let position = view.readingPosition()
    Swag.require(position.isValid() and not panel.isPaged())

    let opened = String.from(window.currentFile)
    window.captureResume()
    let saved = saveViewerState(window)
    window.closeFile()
    completeHome(ref host, window)
    window.resumePoints.clear()
    loadViewerState(window, saved.toSlice())
    let point = window.resumePoint(opened)
    Swag.require(point != null and
                 point.reading.epubPositionVersion == 1 and
                 not point.reading.epubPaged and
                 point.reading.epubTextOffset == position.decodedTextOffset())

    window.home.openRow(0)
    completeQueuedViewerFile(ref host, window)
    for 64 where window.readingState.restoring
    {
        host.fireTimer(window.fileWatchTimer)
    }

    let resumed         = assume cast(*Viewers.Epub.Panel, window.currentView)
    let resumedView     = unwrap resumed.view
    let resumedPosition = resumedView.readingPosition()
    Swag.require(not resumed.isPaged() and resumedPosition.isValid())
    Swag.require(resumedPosition.sourceByteOffset() == position.sourceByteOffset() and
                 resumedPosition.decodedTextOffset() == position.decodedTextOffset())
    Swag.require(Math.abs(resumedPosition.fractionWithinLine() - position.fractionWithinLine()) < 0.02)
}

// A recording is named by its time, anything else by the share already read.
#test
{
    var point: ViewerResumePoint
    point.seconds  = 4332
    point.length   = 7020
    point.progress = 0.62
    Swag.require(point.positionText() == Format.toString(appStrings().home_ResumeAt, "1:12:12"))
    Swag.require(point.shortText() == "1:12:12 / 1:57:00")

    point.seconds, point.length = 0
    point.progress = 0.384
    Swag.require(point.positionText() == Format.toString(appStrings().home_ResumeShare, 38))
    Swag.require(point.shortText() == "38 %")
}

// The folders explored lately stand on the home, most recent first and without repeats; a first
// launch offers the system's places, and the two direct actions stand in for the card.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let datas  = scopeTestFixtureDirectory()
    let parent = String.from(Path.directoryName(datas) orelse "")
    window.systemPlaces.clear()
    window.systemPlaces.add(datas)
    window.systemPlaces.add(Path.combine(datas, "no such folder"))
    window.showEmpty(appStrings().ui_DropTitle)
    completeHomeFolders(ref host, window.home)

    let home = window.home
    Swag.require(home.rows.isEmpty() and not home.explored and home.places.count == 1)
    Swag.require(home.openButton.isLocallyVisible() and home.exploreButton.isLocallyVisible())
    Swag.require(not home.resumeButton.isLocallyVisible() and not home.clearButton.isLocallyVisible())

    window.rememberExplored(datas)
    window.rememberExplored(parent)
    window.rememberExplored(datas.toString())
    Swag.require(window.exploredFolders.count == 2 and window.exploredFolders[0] == datas)
    home.refresh()
    completeHomeFolders(ref host, home)
    Swag.require(home.explored and home.places.count == 2 and home.placeShown(1))
    Swag.require(home.placeName(0) == "fixtures")

    // A chip explores its folder.
    host.click(home.localToSurface(home.placeRect(0).center()))
    Swag.require(window.isExploring())
    completeExplorer(ref host, unwrap window.explorer)
    Swag.require(window.exploredFolders[0] == datas)

    window.clearRecent()
    Swag.require(window.exploredFolders.isEmpty())
}

// The explorer names the action of a file left in its middle by where it takes it up again, in
// the sheet and the lens alike, and opening the file from the explorer resumes it there.
#test
{
    let folder = Testing.tempFilePath("scope-resume-folder-", "")
    expect Directory.create(folder, recurse: true)
    let fileName = resumePdf(6, Path.combine(folder, "left.pdf"))
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)
    assume cast(*PdfDocument.Panel, window.currentView).pdfView.showPage(3)

    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    var index = Swag.U64.Max
    for ref entry, i in explorer.entries where entry.name == "left.pdf"
    {
        index = i
    }

    Swag.require(index < explorer.entries.count)
    explorer.selected = index
    let point = window.resumePoint(explorer.entries[index].path)
    Swag.require(point != null and point.page == 3)
    Swag.require(point.positionText() == explorer.openActionName())
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.OpenChosen).name == point.positionText())

    explorer.activate(index)
    completeQueuedViewerFile(ref host, window)
    for 64 where window.readingState.restoring
    {
        host.fireTimer(window.fileWatchTimer)
    }

    Swag.require(assume cast(*PdfDocument.Panel, window.currentView).pdfView.pageIndex == 3)
}

// A saved film resumes the opened revision; a bit-identical replacement starts from its own beginning.
#test
{
    let fileName    = expect videoPreviewFileAt(Testing.tempFilePath("scope-resume-film-", ".avi"))
    let replacement = Testing.tempFilePath("scope-resume-film-replacement-", ".avi")
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(replacement)
    let original = expect File.version(fileName)
    let bytes    = expect File.readAllBytes(fileName)
    discard expect File.writeAllBytes(replacement, bytes.toSlice())

    var saved: String
    scope
    {
        var host: Testing.HeadlessHost
        host.setup(960, 680)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.openFile(fileName)
        completeQueuedViewerFile(ref host, window)
        let view = assume cast(*Film.Panel, window.currentView)
        pinVideoFrame(view, 2)
        view.setPlaybackRate(1.5)
        window.captureResume()
        let point = unwrap window.resumePoint(fileName)
        Swag.require(point.seconds == view.frameSeconds(2) and point.reading.fileIdentity.count != 0)
        saved = saveViewerState(window)
    }

    scope
    {
        var host: Testing.HeadlessHost
        host.setup(720, 520)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        loadViewerState(window, saved.toSlice())
        window.resumeFile(fileName, fromHistory: false)
        completeQueuedViewerFile(ref host, window)
        let view = assume cast(*Film.Panel, window.currentView)
        Swag.require(view.frameIndex == 2 and view.playbackRate == 1.5 and not window.readingState.restoring)
    }

    expect File.move(fileName, replacement)
    let current = expect File.version(fileName)
    Swag.require(current.size() == original.size() and not current.sameFile(original))

    var host: Testing.HeadlessHost
    host.setup(720, 520)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    loadViewerState(window, saved.toSlice())
    window.resumeFile(fileName, fromHistory: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*Film.Panel, window.currentView)
    Swag.require(view.frameIndex == 0 and view.playbackRate == 1 and not window.readingState.restoring)
}

// Writes an 8-bit mono WAV whose long sample timeline exceeds one-sample precision in seconds.
func writeResumeWave(fileName: string, sampleFrames: u32)
{
    const Rate = 44_100_u32
    var bytes: Array!{u8}
    var header = ByteStream.openWrite(ref bytes)
    header.writeBytes(cast([..] const u8, "RIFF"))
    header.writeLittleEndian(36 + sampleFrames)
    header.writeBytes(cast([..] const u8, "WAVEfmt "))
    header.writeLittleEndian(16_u32)
    header.writeLittleEndian(1_u16)
    header.writeLittleEndian(1_u16)
    header.writeLittleEndian(Rate)
    header.writeLittleEndian(Rate)
    header.writeLittleEndian(1_u16)
    header.writeLittleEndian(8_u16)
    header.writeBytes(cast([..] const u8, "data"))
    header.writeLittleEndian(sampleFrames)
    var stream = expect File.openWrite(fileName)
    Swag.require(expect stream.write(bytes.toSlice()) == bytes.count)
    expect stream.resize(bytes.count + sampleFrames)
}

#[Swag.TestTag("stress")]
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    const SampleFrames = 14_000_000_u32
    const FirstFrame   = 11_289_601_u64
    let fileName    = Testing.tempFilePath("scope-resume-sample-", ".wav")
    let replacement = Testing.tempFilePath("scope-resume-sample-replacement-", ".wav")
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(replacement)
    writeResumeWave(fileName, SampleFrames)
    writeResumeWave(replacement, SampleFrames)
    let original = expect File.version(fileName)

    var saved:      String
    var savedFrame: u64
    scope
    {
        var host: Testing.HeadlessHost
        host.setup(940, 660)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.openFile(fileName)
        completeQueuedViewerFile(ref host, window)
        let view = expect cast(*Sound.Panel, window.currentView)
        Swag.require(view.goToSampleFrame(FirstFrame, remember: false))
        let seconds = view.playbackPosition()
        let rate    = cast(f32, view.sound.sampleRateHz())
        let rounded = cast(u64, Math.round(seconds * rate))
        savedFrame = rounded == FirstFrame ? FirstFrame + 1 : FirstFrame
        Swag.require(view.goToSampleFrame(savedFrame, remember: false))
        let voice = unwrap view.voice
        Swag.require(view.playbackPosition() == seconds and voice.playbackSampleFrame() == savedFrame)

        window.captureResume()
        let point = unwrap window.resumePoint(fileName)
        Swag.require(point.reading.soundSampleFrame == savedFrame and not point.reading.fileIdentity.isEmpty())
        saved = saveViewerState(window)
    }

    scope
    {
        var host: Testing.HeadlessHost
        host.setup(720, 580)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        loadViewerState(window, saved.toSlice())
        window.resumeFile(fileName)
        completeQueuedViewerFile(ref host, window)
        let view  = expect cast(*Sound.Panel, window.currentView)
        let voice = unwrap view.voice
        Swag.require(voice.playbackSampleFrame() == savedFrame and view.backHistory.isEmpty())
    }

    expect File.move(fileName, replacement)
    let current = expect File.version(fileName)
    Swag.require(current.size() == original.size() and not current.sameFile(original))

    var host: Testing.HeadlessHost
    host.setup(720, 580)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    loadViewerState(window, saved.toSlice())
    window.resumeFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let view = expect cast(*Sound.Panel, window.currentView)
    Swag.require(view.playbackPosition() == 0 and not view.playing and not window.readingState.restoring)
}
