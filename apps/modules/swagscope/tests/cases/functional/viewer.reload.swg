#global private

using Core, Gui, Viewers

func firstViewport(wnd: *Wnd)->maybe *ScrollWnd
{
    if wnd is ScrollWnd as scroll
    {
        return scroll
    }

    for child in wnd.children
    {
        if let scroll = firstViewport(deref child)
        {
            return scroll
        }
    }

    return null
}

// The replacement must already be at the saved scroll position when it becomes visible.
#test
{
    let fixtures = [
        {extension: ".html", line: "<p>A paragraph of the document.</p>\n"},
        {extension: ".md",   line: "## Section\n\nA paragraph of the document.\n\n"},
        {extension: ".txt",  line: "A line in the document.\n"},
        {extension: ".cpp",  line: "// A line in the source file.\n"}]

    for fixture in fixtures
    {
        let fileName = Testing.tempFilePath("scope-reload-scroll-", fixture.extension)
        var source: String
        for _ in 2_000
        {
            source += fixture.line
        }

        writeReloadFile(fileName, source)
        defer discard catch File.delete(fileName)

        var host: Testing.HeadlessHost
        host.setup(960, 680)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.openFile(fileName, remember: false)
        completeQueuedViewerFile(ref host, window)
        discard host.render(ref host.surfaceWnd)
        let original       = unwrap window.currentView
        let originalScroll = unwrap firstViewport(original)
        originalScroll.setScrollPos(0, 480)
        let saved = originalScroll.scrollPosition()
        Swag.require(saved.y == 480, fixture.extension)

        window.reloadCurrentFile()
        completeViewerWindowClassification(ref host, window)
        var replacement = unwrap window.instances[window.activeChoiceIndex].view
        Swag.require(replacement != original)
        if fixture.extension == ".html"
        {
            // A second save during the first load still inherits the original position.
            Swag.require(window.instances[window.activeChoiceIndex].waitingForReading)
            let firstReplacement = replacement
            window.reloadCurrentFile()
            completeViewerWindowClassification(ref host, window)
            replacement = unwrap window.instances[window.activeChoiceIndex].view
            Swag.require(replacement != firstReplacement)
        }

        let scroll = unwrap firstViewport(replacement)
        Threading.waitUntil("the replacement to take over", func|host = ref host, window, replacement|()->bool
        {
            if window.currentView == replacement and not window.readingCover.isLocallyVisible()
            {
                return true
            }

            Swag.drainWork()
            host.pump()
            host.fireTimers()
            discard host.render(ref host.surfaceWnd)
            return false
        })

        Swag.require(window.currentView == replacement and not window.readingCover.isLocallyVisible(), fixture.extension)
        discard host.render(ref host.surfaceWnd)
        Swag.require(not window.readingState.restoring and scroll.scrollPosition() == saved,
                     Format.toString("%: restored %, expected %, restoring %", fixture.extension, scroll.scrollPosition(), saved, window.readingState.restoring))
    }
}

// Idle document streams permit exclusive saves before all their content has been consumed.
#test
{
    for extension in [".txt", ".cpp", ".html"]
    {
        let fileName = Testing.tempFilePath("scope-live-", extension)
        var source: String
        for _ in 2_000
        {
            source += extension == ".html" ? "<p>A paragraph in the document before the external edit.</p>\n" : "// A line in the document before the external edit.\n"
        }

        writeReloadFile(fileName, source)
        defer discard catch File.delete(fileName)

        var host: Testing.HeadlessHost
        host.setup(960, 680)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.openFile(fileName, remember: false)
        completeViewerWindowClassification(ref host, window)
        Swag.drainWork()
        if extension == ".txt"
        {
            assume cast(*PlainText.Panel, window.currentView).statisticsTask.wait()
        }

        let key = String.from(window.choices[window.activeChoiceIndex].key)

        // Truncate while the progressive viewer still exists, then let the watcher reload it.
        source += extension == ".html" ? "<p>Replacement content.</p>\n" : "// Replacement content.\n"
        writeReloadFile(fileName, source)
        for _ in 8 where window.pendingFile.isEmpty()
        {
            pollFileWatch(ref host, window)
        }

        Swag.require(not window.pendingFile.isEmpty())
        completeQueuedViewerFile(ref host, window)
        completeReadingRestore(ref host, window)

        Swag.require(window.choices[window.activeChoiceIndex].key == key)
        Swag.require(not window.readingState.restoring and window.currentView != null)
        Swag.require(ViewerFileWatch.observedSize(ref window.fileWatch.current) == source.length)

        // Editors also save by renaming a new file over the original path.
        let replacement = Testing.tempFilePath("scope-replacement-", extension)
        writeReloadFile(replacement, "Short replacement.\n")
        defer discard catch File.delete(replacement)
        expect File.move(fileName, replacement)
        for _ in 8 where window.pendingFile.isEmpty()
        {
            pollFileWatch(ref host, window)
        }

        Swag.require(not window.pendingFile.isEmpty())
        completeQueuedViewerFile(ref host, window)
        Swag.require(ViewerFileWatch.observedSize(ref window.fileWatch.current) == 19)
    }
}

// A PDF snapshot allows exclusive truncation and keeps the page and zoom on automatic reload.
#test
{
    let fileName = Testing.tempFilePath("scope-reload-", ".pdf")
    var document = Pdf.Document.create()
    for _ in 2
    {
        var page = Pdf.Page.create(320, 220)
        document.addPage(#move page)
    }

    expect document.save(fileName)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    with let view = assume cast(*PdfDocument.Panel, window.currentView).pdfView
    {
        .setPageLayout(.Single)
        .setZoom(1.5)
        .showPage(1)
    }

    host.pump()

    let zoomMode = view.zoomMode
    var page     = Pdf.Page.create(320, 220)
    document.addPage(#move page)
    expect document.save(fileName)
    Swag.require(view.pageCount() == 2)
    for _ in 8 where window.pendingFile.isEmpty()
    {
        pollFileWatch(ref host, window)
    }

    Swag.require(not window.pendingFile.isEmpty())
    completeQueuedViewerFile(ref host, window)
    completeReadingRestore(ref host, window)

    let replacement = assume cast(*PdfDocument.Panel, window.currentView).pdfView
    Swag.require(replacement.pageCount() == 3 and replacement.pageIndex == 1)
    Swag.require(replacement.zoom == 1.5 and replacement.zoomMode == zoomMode)
    Swag.require(replacement.pageLayout == .Single)
}

// A much shorter replacement must settle instead of repeatedly restoring an unreachable viewport.
#test
{
    let fileName = Testing.tempFilePath("scope-shrinking-", ".md")
    var source: String
    for index in 12_000
    {
        source += Format.toString("## Section %\n\nA paragraph of the original manuscript.\n\n", index)
    }

    writeReloadFile(fileName, source)
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    host.setReducedMotion(false)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*Markdown.View, window.currentView)
    let originalScroll = assume cast(*ScrollWnd, view.children[0])
    originalScroll.setScrollPos(0, originalScroll.scrollableClientRect().height * 0.75)
    discard host.render(view)
    completeLoading(ref host, "the markdown document to load", func|view|()->bool => view.isLoading())

    Swag.require(originalScroll.scrollPosition().y > 10_000)

    source.clear()
    for index in 400
    {
        source += Format.toString("## Short section %\n\nReplacement paragraph.\n\n", index)
    }

    writeReloadFile(fileName, source)
    for _ in 8 where window.pendingFile.isEmpty()
    {
        pollFileWatch(ref host, window)
    }

    Swag.require(not window.pendingFile.isEmpty())
    completeViewerWindowClassification(ref host, window)

    // The position is restored once the replacement took over from the view first read.
    Threading.waitUntil("the replacement to restore its position", func|host = ref host, window, view|()->bool
    {
        Swag.drainWork()
        host.pump()
        host.fireTimers()
        host.fireTimer(window.fileWatchTimer)
        host.advanceAnimations(0.1)
        if window.readingCover.isLocallyVisible()
        {
            discard host.render(ref host.surfaceWnd)
        }

        if window.readingState.restoring or
           window.readingCover.isLocallyVisible() or
           not window.pendingFile.isEmpty() or
           not (window.currentView is Markdown.View) or
           window.currentView == cast(*Wnd, view)
        {
            return false
        }

        host.finishAnimations()

        return not (assume cast(*Markdown.View, window.currentView)).isLoading()
    })

    let replacement = assume cast(*Markdown.View, window.currentView)
    Swag.require(not window.readingState.restoring and not replacement.isLoading())
    let scroll   = assume cast(*ScrollWnd, replacement.children[0])
    let position = scroll.scrollPosition()
    for _ in 32
    {
        host.fireTimers()
        host.fireTimer(window.fileWatchTimer)
        host.finishAnimations()
        Swag.require(window.pendingFile.isEmpty() and not window.readingState.restoring)
        Swag.require(scroll.scrollPosition() == position and not replacement.isLoading())
    }
}

// Among present files, a changed creation time takes precedence over a length change.
#test
{
    var a: ViewerFileWatch.Observation
    a.info.size = 12
    a.info.creationTime.year = 2025
    var b = a
    Swag.require(ViewerFileWatch.classify(a, b) == .None)
    b.info.lastWriteTime.year = 2026
    Swag.require(ViewerFileWatch.classify(a, b) == .Modified)
    b.info.size = 13
    Swag.require(ViewerFileWatch.classify(a, b) == .Grew)
    b.info.size = 11
    Swag.require(ViewerFileWatch.classify(a, b) == .Shrank)
    b.info.creationTime.year = 2026
    Swag.require(ViewerFileWatch.classify(a, b) == .Replaced)
    b = a
    b.info.creationTime = {}
    Swag.require(ViewerFileWatch.classify(a, b) == .Modified)
}

#test
{
    let path        = Testing.tempFilePath("scope-watch-original-", ".txt")
    let replacement = Testing.tempFilePath("scope-watch-replacement-", ".txt")
    defer discard catch File.delete(path)
    defer discard catch File.delete(replacement)
    writeReloadFile(path, "First revision")
    writeReloadFile(replacement, "Other revision")
    let original = ViewerFileWatch.observe(path)
    expect File.move(path, replacement)
    let replaced = ViewerFileWatch.observe(path)
    Swag.require(original.hasVersion and
                 replaced.hasVersion and
                 original.version.size() == replaced.version.size())
    Swag.require(ViewerFileWatch.classify(original, replaced) == .Replaced)
}

// A vanished path leaves the open snapshot in place. Restoring the same inode and timestamps
// still refreshes the reader after two stable observations.
#test
{
    let fileName = Testing.tempFilePath("scope-watch-present-", ".txt")
    let hidden   = Testing.tempFilePath("scope-watch-renamed-", ".txt")
    writeReloadFile(fileName, "A line in the original document.\n")
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(hidden)

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let original = unwrap window.currentView
    let metadata = expect File.info(fileName)

    expect File.move(hidden, fileName)
    pollFileWatch(ref host, window)
    Swag.require(window.fileWatch.availability == .Present and window.pendingFile.isEmpty())
    for _ in 8 where window.fileWatch.availability == .Present
    {
        pollFileWatch(ref host, window)
    }

    Swag.require(window.fileWatch.availability == .Missing)
    Swag.require(window.currentView == original and window.pendingFile.isEmpty())
    expect File.move(fileName, hidden)
    Swag.require(ViewerFileWatch.sameMetadata(metadata, expect File.info(fileName)))
    for _ in 8 where window.pendingFile.isEmpty()
    {
        pollFileWatch(ref host, window)
    }

    Swag.require(not window.pendingFile.isEmpty())
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.fileWatch.availability == .Present)
    Swag.require(window.instances[window.activeChoiceIndex].view != original)
}

// Manual reload uses the same state transfer for a transformed, panned image.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let fileName = Path.combine(testSourceRoot(#curlocation), "fixtures/png/title.png")
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    with let view = assume cast(*Picture.Panel, window.currentView).imageView
    {
        .setZoom(2)
        .mirrorHorizontally()
        .rotateClockwise()
        .setPanOffset({31, -47})
    }

    let pan = view.panOffset
    window.reloadCurrentFile()
    completeQueuedViewerFile(ref host, window)
    host.fireTimer(window.fileWatchTimer)
    let replacement = assume cast(*Picture.Panel, window.currentView).imageView
    Swag.require(not replacement.isFitted and replacement.zoom == 2)
    Swag.require(replacement.rotationQuarterTurns == 1 and replacement.isMirrored)
    Swag.require(replacement.panOffset == pan)
}

// Counting follows decoded scalars, source lines, and Unicode whitespace across chunk boundaries.
#test
{
    var counter: TextStatisticsCounter
    Swag.require(counter.finish().lines == 0 and counter.finish().words == 0 and counter.finish().characters == 0)
    counter.append("\uFEFF")
    Swag.require(counter.finish().lines == 0 and counter.finish().words == 0 and counter.finish().characters == 0)
    counter.append("one two\r")
    counter.append("\nthree\u00a0four\nlast")
    let result = counter.finish()
    Swag.require(result.lines == 3 and result.words == 5 and result.characters == 24)
}

// Line ends are counted by convention, a carriage return pairing with a line feed that arrives
// in the next chunk, and named alone or each with its count.
#test
{
    var mixed: TextStatisticsCounter
    mixed.append("one\r")
    mixed.append("\ntwo\nthree\rfour\r\n")
    let ends = mixed.finish()
    Swag.require(ends.crlf == 2 and ends.lf == 1 and ends.cr == 1 and ends.lines == 4)
    Swag.require(ends.lineEnds() == "CRLF 2 · LF 1 · CR 1")

    var unix: TextStatisticsCounter
    unix.append("a\nb\n")
    Swag.require(unix.finish().lineEnds() == "LF")

    var single: TextStatisticsCounter
    single.append("no break")
    Swag.require(single.finish().lineEnds().isEmpty() and single.finish().unended)

    // The sheet adds that the last line has no break, only to a text that has line breaks.
    var unended: TextStatisticsCounter
    unended.append("a\nb")
    let counted = unended.finish()
    Swag.require(counted.unended and not unix.finish().unended)
    var data: MediaInfoData
    data.addTextStatistics(ref counted)
    let alone = single.finish()
    data.addTextStatistics(ref alone)
    var lineEnds: Array!{String}
    for row in data.rows where row.field == .LineEnds
    {
        lineEnds.add(row.value)
    }

    Swag.require(lineEnds.count == 1 and lineEnds[0] == "LF · no break after the last line", lineEnds.count ? lineEnds[0].toString() : "")

    // The longest line, the control characters and the characters the decoder could not read.
    var odd: TextStatisticsCounter
    odd.append("short\nthe longest line\r\nbell\x07 and \uFFFD\n")
    let oddTotals = odd.finish()
    Swag.require(oddTotals.longest == 16 and oddTotals.controls == 1 and oddTotals.replaced == 1, Format.toString("% % %", oddTotals.longest, oddTotals.controls, oddTotals.replaced))
}
