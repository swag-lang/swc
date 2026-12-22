#global private

using Core, Gui, Gui.Testing, Viewers

func storeSearchBook(first, second: string)->String fail
{
    const Container = "<container><rootfiles><rootfile full-path=\"book.opf\"/></rootfiles></container>"
    const Package   = """
        <package><manifest>
        <item id="first" href="first.xhtml" media-type="application/xhtml+xml"/>
        <item id="second" href="second.xhtml" media-type="application/xhtml+xml"/>
        </manifest><spine><itemref idref="first"/><itemref idref="second"/></spine></package>
        """
    let firstBytes = try Text.encode(first, .Utf8, includeBom: true)
    let entries    = [StoredZipFile{"mimetype", cast([..] const u8, "application/epub+zip")},
                      StoredZipFile{"META-INF/container.xml", cast([..] const u8, Container)},
                      StoredZipFile{"book.opf", cast([..] const u8, Package)},
                      StoredZipFile{"first.xhtml", firstBytes.toSlice()},
                      StoredZipFile{"second.xhtml", cast([..] const u8, second)}]
    let file = Testing.tempFilePath("scope-epub-search-", ".epub")
    defer #fail discard catch File.delete(file)
    discard try File.writeAllBytes(file, storedZipBytes(entries[until entries.count]).toSlice())
    return file
}

func finishEpubSearch(host: *HeadlessHost, window: *ViewerWindow)
{
    for 8 where window.searchTimer
    {
        let view = assume cast(*Epub.Panel, window.currentView)
        view.regexSearch.task.wait()
        host.fireTimer(window.searchTimer)
    }

    Swag.require(window.searchTimer == null and window.searchComplete)
}

// Scoped patterns match the text of each chapter, even when it starts with a BOM.
#test
{
    const First  = "<html><body><p>Préface. Été 18.</p></body></html>"
    const Second = "<html><body><p>Deuxième. Été 42.</p></body></html>"
    let file = expect storeSearchBook(First, Second)
    defer discard catch File.delete(file)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, file, true)
    let view   = assume cast(*Epub.Panel, window.currentView)
    window.showSearch()
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("book: Été [0-9]+")
    Swag.require(window.searchTimer != null and window.searchMatches.isEmpty())
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.count == 2 and window.searchBox.isValid())
    for source, index in ["Préface. Été 18.", "Deuxième. Été 42."]
    {
        let match = window.searchMatches[index]
        Swag.require(match.major == index and
                     match.offset == Utf8.indexOf(source, "Été") and
                     match.length == "Été 00".count)
    }

    view.showChapter(1)
    window.searchBox.setText("chapter: ^Deuxième")
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.count == 1 and
                 window.searchMatches[0].major == 1 and
                 window.searchMatches[0].offset == 0)

    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    window.searchBox.setText("chapitre: Été [0-9]+")
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.count == 1 and window.searchMatches[0].major == 1)
    window.searchBox.setText("livre: Été [0-9]+")
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.count == 2)

    window.searchBox.setText("livre: (")
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.isEmpty() and
                 window.searchCountLabel.text() == "!" and
                 not window.searchBox.isValid())
    Swag.require(window.searchBox.toolTip == appStrings().ui_SearchInvalidRegularExpression)
    window.searchBox.setText("livre: (?:a{128}){128}")
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.isEmpty() and
                 window.searchCountLabel.text() == "!" and
                 window.searchBox.isValid())
    Swag.require(window.searchBox.toolTip == appStrings().ui_SearchRegexPatternLimit)
    window.searchBox.setText("livre: Été 42")
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.count == 1 and
                 window.searchMatches[0].major == 1 and
                 window.searchBox.isValid() and
                 window.searchError.isEmpty())
}

// Each chapter fits individually. A book-wide query exhausts the same budget on chapter two.
#test
{
    var filler: String = "<p>"
    for 40_000
    {
        filler += 'x'_u8
    }

    filler += "</p>"
    let first  = Format.toString("<html><body><p>needle first</p>%</body></html>", filler)
    let second = Format.toString("<html><body><p>needle second</p>%</body></html>", filler)
    let file   = expect storeSearchBook(first, second)
    defer discard catch File.delete(file)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    let view   = assume cast(*Epub.Panel, window.currentView)
    window.showSearch()
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("chapter: needle")
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.count == 1 and window.searchMatches[0].major == 0)
    view.showChapter(1)
    window.searchBox.setText("chapitre: needle")
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.count == 1 and window.searchMatches[0].major == 1)

    window.searchBox.setText("book: needle")
    Swag.require(window.searchTimer != null and window.searchMatches.isEmpty())
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.isEmpty() and
                 window.searchCountLabel.text() == "!")
    Swag.require(window.searchBox.toolTip == appStrings().ui_SearchRegexWorkLimit)

    window.searchBox.setText("chapter: second")
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.count == 1 and
                 window.searchMatches[0].major == 1 and
                 window.searchError.isEmpty())
}

// Even a completed worker cannot publish once the query was cancelled or superseded.
#test
{
    let file = expect storeSearchBook("<html><body><p>first match</p></body></html>",
                                      "<html><body><p>second match</p></body></html>")
    defer discard catch File.delete(file)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, file, true)
    let view   = assume cast(*Epub.Panel, window.currentView)
    window.showSearch()
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("book: match")
    view.regexSearch.task.wait()
    Swag.require(window.searchTimer != null and window.searchMatches.isEmpty())
    window.cancelSearch()
    host.fireTimers()
    Swag.require(window.searchCancelled and window.searchComplete and window.searchTimer == null)
    Swag.require(window.searchMatches.isEmpty() and not view.regexSearch.task.isDone())

    window.searchBox.setText("book: first")
    Swag.require(window.searchTimer != null and window.searchMatches.isEmpty())
    window.searchBox.setText("book: second")
    finishEpubSearch(ref host, window)
    Swag.require(not window.searchCancelled and
                 window.searchMatches.count == 1 and
                 window.searchMatches[0].major == 1)

    let extracted = Path.combine(view.book.root, view.book.chapters[0].path)
    window.searchBox.setText("book: match")
    Swag.require(window.searchTimer != null and window.searchMatches.isEmpty())
    window.queueFile(scopeTestFixturePath("epub/sample.epub"), remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(not File.exists(extracted) and window.searchMatches.isEmpty())
}

// A book may exhaust its byte allowance before the matcher reaches its work allowance.
#[Swag.TestTag("stress")]
#test
{
    let path = Testing.tempFilePath("scope-epub-regex-bytes-", ".xhtml")
    defer discard catch File.delete(path)
    const Begin = "<html><p>word</p><!--"
    const End   = "--></html>"
    var bytes: Array!{u8}
    bytes.resize(Epub.RegexSearch.SourceByteLimit / 2 + 1)
    bytes.fill(' '_u8)
    Memory.copy(bytes.storage(), Begin.buffer, Begin.count)
    Memory.copy(bytes.storage() + bytes.count - End.count, End.buffer, End.count)
    discard expect File.writeAllBytes(path, bytes.toSlice())

    var search: Epub.RegexSearch
    Swag.require(search.start(#raw "\Aword", {regularExpression: true}))
    let scanned = search.collectChapter(path, 0)
    Swag.require(scanned)
    Swag.require(search.pending.count == 1)
    Swag.require(not search.collectChapter(path, 1))
    let result = search.finish()
    Swag.require(result.matches.isEmpty() and search.pending.isEmpty())
    let message = Format.toString(Epub.texts().ui_SearchSourceLimit, StrConv.toDisplaySize(Epub.RegexSearch.SourceByteLimit))
    Swag.require(result.report().error == message)
}

// A phrase of a book is found across its markup, and only in what the chapter shows.
#test
{
    let file = expect storeSearchBook("<html><body class='passage'><p>The <i>first</i> passage</p></body></html>",
                                      "<html><body><p>The second <b>pas</b>sage&#160;ends</p></body></html>")
    defer discard catch File.delete(file)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, file, true)
    window.showSearch()
    window.searchBox.setText("passage")
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.count == 2)
    window.searchBox.setText("first passage")
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.count == 1 and window.searchMatches[0].major == 0)
    window.searchBox.setText("second passage ends")
    finishEpubSearch(ref host, window)
    Swag.require(window.searchMatches.count == 1 and window.searchMatches[0].major == 1)

    let view = assume cast(*Epub.Panel, window.currentView)
    completeQueuedViewerFile(ref host, window)
    var bounds: Pixel.Math.Rectangle
    Swag.require(view.chapter == 1 and view.view!.searchMatchRect(ref bounds) and bounds.width > 60)
}
