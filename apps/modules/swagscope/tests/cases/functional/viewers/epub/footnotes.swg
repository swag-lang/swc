#global private

using Core, Gui, Gui.Testing, Viewers

// Makes a compact EPUB with spine noterefs and one separate note document.
func footnoteEpub()->String
{
    const Container     = """
        <?xml version="1.0"?>
        <container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>
        """
    const Package       = """
        <package><metadata/><manifest>
        <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
        <item id="two" href="Text/two.xhtml" media-type="application/xhtml+xml"/>
        <item id="notes" href="Notes/end.xhtml" media-type="application/xhtml+xml"/>
        <item id="missing" href="Notes/missing.xhtml" media-type="application/xhtml+xml"/>
        </manifest><spine><itemref idref="one"/><itemref idref="two"/></spine></package>
        """
    const FirstChapter  = """
        <html><body><p>First ParentOnlySearchMarker<a id="ref1" epub:type="noteref" href="../Notes/end.xhtml#fn1">1</a>
        <a epub:type="noteref" href="../Notes/end.xhtml#ordinary">not a note target</a>
        <a href="../Notes/end.xhtml#fn3">unmarked</a>
        <a epub:type="noteref" href="../Notes/missing.xhtml#missing">missing</a>
        <a epub:type="noteref" href="../../../outside.xhtml#unsafe">unsafe</a>
        <a epub:type="noteref" href="https://example.org/note#external">external</a></p></body></html>
        """
    const SecondChapter = """
        <html><body><p id="s2">Second<a role="doc-noteref" href="../Notes/end.xhtml#fn2">2</a>
        <a epub:type="noteref" href="one.xhtml#inside-spine">spine target</a></p></body></html>
        """
    const Notes         = """
        <html><body><aside epub:type="footnote" id="fn1">First note</aside>
        <aside role="doc-footnote" id="fn2">Second note</aside><aside epub:type="footnote" id="fn3">Unreferenced note</aside>
        <p id="ordinary">Not a marked note.</p>
        <a href="../Text/two.xhtml#s2">Continue reading</a></body></html>
        """
    let bytes = storedZipBytes([{name: "mimetype", bytes: cast([..] const u8, "application/epub+zip")},
                                {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
                                {name: "book.opf", bytes: cast([..] const u8, Package)},
                                {name: "Text/one.xhtml", bytes: cast([..] const u8, FirstChapter)},
                                {name: "Text/two.xhtml", bytes: cast([..] const u8, SecondChapter)},
                                {name: "Notes/end.xhtml", bytes: cast([..] const u8, Notes)}])
    let fileName = Testing.tempFilePath("scope-epub-footnotes-", ".epub")
    expect File.writeAllBytes(fileName, bytes.toSlice())
    return fileName
}

func completeEpubHome(host: *HeadlessHost, window: *ViewerWindow)
{
    Threading.waitUntil("the home page to show", func|host, window|()->bool
    {
        if window.home.isLocallyVisible()
        {
            return true
        }

        Swag.drainWork()
        host.pump()
        if window.startupTimer
        {
            host.fireTimer(window.startupTimer)
        }

        return window.home.isLocallyVisible()
    })

    Swag.require(window.home.isLocallyVisible())
}

// Only marked links to real, non-spine XHTML note fragments enter the catalog.
#test
{
    let fileName = footnoteEpub()
    defer discard catch File.delete(fileName)

    let book = expect Epub.Book.load(fileName)
    let refs = book.footnotes.references.toSlice()
    Swag.require(refs.count == 2)
    Swag.require(refs[0].sourceChapter == 0 and
                 refs[0].targetPath == "Notes/end.xhtml" and
                 refs[0].targetFragment == "fn1")
    Swag.require(refs[1].sourceChapter == 1 and
                 refs[1].targetPath == "Notes/end.xhtml" and
                 refs[1].targetFragment == "fn2")
    Swag.require(book.footnotes.find(0, "Notes/end.xhtml", "fn1") != null)
    Swag.require(book.footnotes.find(0, "Notes/end.xhtml", "fn2") == null)
    Swag.require(book.footnotes.find(0, "Notes/end.xhtml", "ordinary") == null)
    Swag.require(book.footnotes.find(0, "Notes/end.xhtml", "fn3") == null)
    Swag.require(book.footnotes.find(1, "Notes/end.xhtml", "fn2") != null)
}

// A catalogued note opens in the reading view and Back/Forward restore the referring chapter.
#test
{
    let fileName = footnoteEpub()
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, fileName, true)
    let view   = assume cast(*Epub.Panel, window.currentView)
    Swag.require(view.chapter == 0 and view.resource.isEmpty())
    view.setPaged(true)
    Swag.require(view.isPaged())
    view.showChapter(0, "ref1")
    Swag.require(view.fragment == "ref1")

    view.followLink("../Notes/end.xhtml#fn1")
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 0 and view.resource == "Notes/end.xhtml" and view.fragment == "fn1")

    view.followLink("../Text/two.xhtml#s2")
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 1 and view.resource.isEmpty())

    view.goBack()
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 0 and view.resource == "Notes/end.xhtml" and view.fragment == "fn1")

    view.goForward()
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 1 and view.resource.isEmpty())

    view.goBack()
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 0 and view.resource == "Notes/end.xhtml" and view.fragment == "fn1")
    view.goBack()
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 0 and view.resource.isEmpty() and view.fragment == "ref1" and view.isPaged())

    view.goForward()
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 0 and view.resource == "Notes/end.xhtml" and view.fragment == "fn1")
}

// Chapter-scoped search from a note must open the matching spine chapter before using its source offset.
#test
{
    let fileName = footnoteEpub()
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, fileName, true)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    panel.followLink("../Notes/end.xhtml#fn1")
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.resource == "Notes/end.xhtml")

    var readingState: ViewerReadingState
    readingState.capture(ref window.instances[window.activeChoiceIndex], "epub", "")
    let referrer = panel.history.backVisits.back()
    Swag.require(readingState.epubChapter == 0 and
                 readingState.epubSourceOffset == referrer.position.sourceByteOffset())

    var matches: Array!{Viewer.SearchMatch}
    var progress = 0_u64
    Swag.require(panel.collectSearchMatches("chapter: ParentOnlySearchMarker", {}, ref progress, ref matches))
    Swag.require(matches.count == 1 and panel.revealSearchMatch(matches[0], "ParentOnlySearchMarker"))
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.resource.isEmpty() and
                 panel.chapter == 0 and
                 panel.view!.findText("ParentOnlySearchMarker"))

    panel.goBack()
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.resource == "Notes/end.xhtml" and panel.fragment == "fn1")
}

// Closing from a marked note keeps a resume point at its referring spine passage.
#test
{
    let fileName = footnoteEpub()
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    host.setup(860, 640)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.systemPlaces.clear()
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let panel = assume cast(*Epub.Panel, window.currentView)
    panel.setPaged(true)
    Swag.require(panel.isPaged())
    panel.followLink("../Notes/end.xhtml#fn1")
    completeQueuedViewerFile(ref host, window)

    let referrer = panel.history.backVisits.back()
    Swag.require(referrer.position.isValid())
    window.captureResume()
    let point = window.resumePoint(fileName)
    Swag.require(point != null and
                 point.reading.epubChapter == 0 and
                 point.reading.epubSourceOffset == referrer.position.sourceByteOffset())

    let offset = referrer.position.sourceByteOffset()
    window.closeFile()
    completeEpubHome(ref host, window)
    window.home.openRow(0)
    completeQueuedViewerFile(ref host, window)
    completeReadingRestore(ref host, window)

    let resumed = assume cast(*Epub.Panel, window.currentView)
    Swag.require(resumed.isPaged() and
                 resumed.resource.isEmpty() and
                 resumed.chapter == 0 and
                 resumed.view!.readingPosition().sourceByteOffset() == offset)
}

// Unmarked, external, missing and out-of-package links cannot open note resources.
#test
{
    let fileName = footnoteEpub()
    defer discard catch File.delete(fileName)
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, fileName, true)
    let view   = assume cast(*Epub.Panel, window.currentView)

    view.followLink("../Notes/end.xhtml#fn3")
    view.followLink("https://example.org/note#external")
    view.followLink("../Notes/missing.xhtml#missing")
    view.followLink("../../../outside.xhtml#unsafe")
    Swag.require(view.chapter == 0 and view.resource.isEmpty())
}
