#global private

using Core, Gui, Pixel, Viewers

// Runs the search to its last match, then decodes the slide it opened.
private func completeDeckSearch(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    let view = assume cast(*Pptx.Panel, window.currentView)
    drainViewerSearch(host, window)
    Swag.require(window.searchComplete)
    finishDecoding(host, view)
    completeLoading(host, "the opened slide to load", func|view|()->bool => view.view!.isLoading())
}

private func searchDeck(host: *Testing.HeadlessHost, window: *ViewerWindow, query: string)
{
    window.showSearch()
    window.searchBox.setText(query)
    completeDeckSearch(host, window)
}

// Returns where the current match is marked, which must be inside the slide.
private func markedMatch(window: *ViewerWindow)->Math.Rectangle
{
    let view = assume cast(*Pptx.Panel, window.currentView)
    var bounds: Math.Rectangle
    Swag.require(window.instances[window.activeChoiceIndex].searchBounds!(window.searchMatches[window.searchIndex], ref bounds))
    Swag.require(bounds.width > 4 and bounds.height > 4 and view.pageBounds().contains(bounds.center()))
    return bounds
}

// Both deck formats find words across slides, open the slide of a match and mark it there.
#test
{
    for name in ["pptx/poi-sample.pptx", "odp/poi-sample.odp"]
    {
        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, scopeTestFixturePath(name), false)
        let view   = assume cast(*Pptx.Panel, window.currentView)
        Swag.require(window.searchBox.isEnabled(), name)
        searchDeck(ref host, window, "SLIDE")
        Swag.require(window.searchMatches.count == 3 and view.slide == 0, name)
        Swag.require(window.searchMatches[1].major == 0 and window.searchMatches[2].major == 1, name)

        let title = markedMatch(window)
        window.findNext()
        Swag.require(view.slide == 0 and markedMatch(window).y > title.y, name)
        window.findNext()
        Swag.require(view.slide == 1 and window.searchCountLabel.text() == "3/3", name)
        discard markedMatch(window)

        // Turning the slide leaves the mark on its own slide, where it is found again.
        view.turn(-1)
        var bounds: Math.Rectangle
        let session = ref window.instances[window.activeChoiceIndex]
        Swag.require(not session.searchBounds!(window.searchMatches[2], ref bounds), name)
        view.turn(1)
        discard markedMatch(window)

        window.findNext()
        Swag.require(view.slide == 0 and window.searchCountLabel.text() == "1/3", name)
        window.findPrevious()
        Swag.require(view.slide == 1, name)

        window.searchBox.setText("")
        Swag.require(window.searchMatches.isEmpty() and not session.searchBounds({1, 0, 0, 5}, ref bounds), name)
        searchDeck(ref host, window, "absent words")
        Swag.require(window.searchMatches.isEmpty() and window.searchCountLabel.text() == "0/0", name)
    }
}

// Table cells and merged cells are found one by one; a phrase never runs from a cell into the next.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/table.pptx"), true)
    searchDeck(ref host, window, "Second half")
    Swag.require(window.searchMatches.count == 1)
    discard markedMatch(window)
    searchDeck(ref host, window, "half second")
    Swag.require(window.searchMatches.isEmpty())
    window.setSearchOption(ViewerCommands.RegularExpression)
    searchDeck(ref host, window, "Q[12]")
    Swag.require(window.searchMatches.count == 2 and window.searchMatches[1].length == 2)
    discard markedMatch(window)
    searchDeck(ref host, window, "Q[")
    Swag.require(not window.searchBox.isValid() and window.searchMatches.isEmpty())
}

// A search covers what the deck shows: notes are found once they are the text being read.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/poi-sample.pptx"), false)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    searchDeck(ref host, window, "THIS LINE IS BOLD")
    Swag.require(window.searchMatches.isEmpty())
    view.showNotes()
    completeDeckSearch(ref host, window)
    Swag.require(window.searchMatches.count == 1 and window.searchMatches[0].major == 1 and view.slide == 0)
    window.findNext()
    Swag.require(view.slide == 1)
    discard markedMatch(window)
    view.setTextMode(true)
    completeDeckSearch(ref host, window)
    Swag.require(window.searchMatches.isEmpty())
}

// A long deck is searched without decoding it into memory. Reaching a distant match reads its slide.
#test
{
    for drawing in [false, true]
    {
        let file = drawing ? longDrawing() : longDeck()
        defer discard catch File.delete(file)
        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, file, false)
        let view   = assume cast(*Pptx.Panel, window.currentView)
        finishDecoding(ref host, view)
        searchDeck(ref host, window, "number 29")
        Swag.require(window.searchMatches.count == 11 and view.slide == 28)
        Swag.require(decodedSlides(view) <= Pptx.OpeningSlides + 3)
        window.findPrevious()
        Swag.require(view.slide == 298)
        finishDecoding(ref host, view)
        discard markedMatch(window)

        // The kept text answers the next query, and a theme change keeps the mark.
        searchDeck(ref host, window, "number 300")
        Swag.require(window.searchMatches.count == 1 and view.slide == 299)
        window.applyTheme(window.themeIndex == 0 ? 1 : 0)
        host.pump()
        discard markedMatch(window)
    }
}

// Closing the window, or replacing its query, while the worker reads the deck leaves nothing behind.
#test
{
    let file = longDeck()
    defer discard catch File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    window.showSearch()
    window.searchBox.setText("Slide")
    window.searchBox.setText("number 7")
    completeDeckSearch(ref host, window)
    Swag.require(window.searchMatches.count == 11 and window.searchMatches[0].major == 6)
    window.searchBox.setText("Slide")
    window.openFile(scopeTestFixturePath("pptx/sample.pptx"))
    completeViewerWindowClassification(ref host, window)
    Threading.waitUntil("the shorter deck to replace the long one", func|host = ref host, window|()->bool
    {
        Swag.drainWork()
        host.pump()
        host.fireTimers()
        return (assume cast(*Pptx.Panel, window.currentView)).presentation.slides.count != LongDeckSlides
    })

    let deck = assume cast(*Pptx.Panel, window.currentView)
    Swag.require(deck.presentation.slides.count < 5 and window.searchMatches.isEmpty())
}

// Opening the file again keeps the query, and its matches come from the new content.
#test
{
    let file = longDeck()
    defer discard catch File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    searchDeck(ref host, window, "number 1")
    Swag.require(window.searchMatches.count == 111)
    discard expect File.writeAllBytes(file, (expect File.readAllBytes(scopeTestFixturePath("pptx/table.pptx"))).toSlice())
    window.searchBox.setText("Q")
    window.reloadCurrentFile()
    Threading.waitUntil("the shorter deck to replace the long one", func|host = ref host, window|()->bool
    {
        Swag.drainWork()
        host.pump()
        host.fireTimers()
        return (assume cast(*Pptx.Panel, window.currentView)).presentation.slides.count != LongDeckSlides
    })

    let view = assume cast(*Pptx.Panel, window.currentView)
    completeDeckSearch(ref host, window)
    Swag.require(view.presentation.slides.count == 1 and window.searchBox.text() == "Q")
    Swag.require(window.searchMatches.count == 4 and window.searchMatches[3].major == 0)
    discard markedMatch(window)
}

// A slide that can no longer be read is left out, and the count says that the search is partial.
#test
{
    let file = longDeck()
    defer discard catch File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    window.stopTimer(ref window.fileWatchTimer)
    finishDecoding(ref host, view)
    discard expect File.writeAllText(file, "replaced")
    searchDeck(ref host, window, "number")
    Swag.require(view.search.incomplete and window.searchMatches.isEmpty())
    Swag.require(Utf8.contains(window.searchCountLabel.toolTip, Pptx.texts().ui_SearchIncomplete))
}

// A reader that holds the worker of a search until the search is cancelled, then reads the deck.
private struct HeldReader
{
    read:    ReadSearchText
    reading: Swag.AtomicValue!{u32}
    ended:   Swag.AtomicValue!{u32}
}

// Closing the window lets go of a deck that a search still reads.
#test
{
    let file = longDeck()
    defer discard catch File.delete(file)
    for _ in 8
    {
        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, file, false)
        let view   = assume cast(*Pptx.Panel, window.currentView)
        var held   = HeldReader{read: unwrap view.search.nextReader}
        view.search.nextReader = func|held = ref held|(cursor, text)->bool
        {
            held.reading.store(1)
            while not Swag.isCancelled()
            {
                Threading.Thread.yield()
            }

            let more = held.read(cursor, text)
            held.ended.store(1)
            return more
        }

        window.showSearch()
        window.searchBox.setText("number")
        host.fireTimer(window.searchTimer)
        Threading.waitUntil("the search to read the deck", func|held = ref held|()->bool => held.reading.load() != 0)
        Swag.require(window.searchTimer != null and view.search.owner != null)

        // The view waits for its worker, which reads the deck once more, before it goes.
        window.destroy()
        host.pump()
        Swag.require(held.ended.load() != 0)
        host.shutdown()
    }
}

// Chart labels are words of their slide. An OpenDocument chart is a picture on the fitted slide,
// and its series and values are found in the text reading mode.
#test
{
    for source in [{file: "pptx/chart-secondary-axis.pptx", word: "South", asText: false}, {file: "odp/objects/objects.odp", word: "Paper", asText: true}]
    {
        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, scopeTestFixturePath(source.file), false)
        searchDeck(ref host, window, source.word)
        Swag.require(window.searchMatches.isEmpty() == source.asText, source.file)
        (assume cast(*Pptx.Panel, window.currentView)).setTextMode(source.asText)
        completeDeckSearch(ref host, window)
        Swag.require(window.searchMatches.count, source.file)
        window.findNext()
        completeDeckSearch(ref host, window)
        discard markedMatch(window)
    }
}
