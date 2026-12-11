#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing

func completeResultRows(host: *HeadlessHost, pane: *ViewerSearchResults)
{
    for 4_096 where pane.timer
    {
        host.fireTimer(pane.timer)
        if pane.timer
        {
            Threading.Thread.sleep(1_ms)
        }
    }

    Swag.require(pane.timer == null,
                 Format.toString("Search result reads still scheduled (pending %, done %, cached %, rows %).",
                                 pane.load.isPending(),
                                 pane.load.isDone(),
                                 pane.snippets.count,
                                 pane.list.lineCount()))
}

// The same result is selected by the list, the search status and the document. Escape returns
// focus to Find and preserves its match index for Next and Previous.
#test
{
    let path = tempFilePath("scope-search-results-", ".txt")
    defer discard catch File.delete(path)
    let bytes = expect Text.encode("Anchor one\nanchor two\n", .Utf16Le, includeBom: true)
    expect File.writeAllBytes(path, bytes.toSlice())

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false, width: 640)
    window.showSearch()
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("anchor")
    completeViewerSearch(ref host, window)
    let pane = window.searchResults
    Swag.require(not pane.isLocallyVisible() and window.searchMatches.count == 2)

    window.sendCommandEvent(ViewerCommands.SearchResults)
    completeResultRows(ref host, pane)
    discard host.render(window)
    Swag.require(pane.isLocallyVisible() and pane.list.listView.hasFocus())
    Swag.require(pane.list.isVirtual and pane.list.lineCount() == 2)
    Swag.require(pane.snippets.count == 2 and pane.snippets[0] == "Anchor" and pane.snippets[1] == "anchor")
    Swag.require(window.searchMatches[1].offset == 24)
    Swag.require(pane.position.bottom() < window.searchBar.clientRect().bottom())

    host.keyPress(.Down)
    Swag.require(pane.list.focusIndex == 1 and window.searchIndex == 0)
    host.keyPress(.Return)
    Swag.require(pane.list.listView.hasFocus() and window.searchIndex == 1 and window.searchMatch == 24)
    Swag.require(pane.list.isLineSelected(1) and window.searchCountLabel.text() == "2/2")

    host.keyPress(.Escape)
    completeResultRows(ref host, pane)
    Swag.require(not pane.isLocallyVisible() and window.searchBox.hasFocus())
    Swag.require(pane.snippets.isEmpty() and window.searchMatches.count == 2)
    window.findNext()
    Swag.require(window.searchIndex == 0)
}

// Scrolling queues only the newly visible result rows. Replacing the document before reading the
// next batch must not fill old offsets with text from the replacement.
#test
{
    let path        = tempFilePath("scope-search-results-scroll-", ".txt")
    let replacement = tempFilePath("scope-search-results-replacement-", ".txt")
    defer discard catch File.delete(path)
    defer discard catch File.delete(replacement)
    var source: String
    for 48
    {
        source += "needle line\n"
    }

    discard expect File.writeAllText(path, source)
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    window.showSearch()
    window.searchBox.setText("needle")
    completeViewerSearch(ref host, window)
    window.sendCommandEvent(ViewerCommands.SearchResults)
    let pane = window.searchResults
    completeResultRows(ref host, pane)
    Swag.require(pane.snippets.count > 0 and pane.snippets.count < pane.list.lineCount())
    Swag.require(pane.snippets[0] == "needle")
    discard host.render(window)

    pane.list.ensureVisibleLine(47)
    Swag.require(pane.timer != null)
    source.replace("needle", "spoons")
    discard expect File.writeAllText(replacement, source)
    expect File.move(path, replacement)
    completeResultRows(ref host, pane)
    Swag.require(pane.unavailable and pane.snippets.isEmpty() and pane.list.lineCount() == 0)
    Swag.require(window.searchMatch == 0)
}

// Closing the pane while it owns a worker drops its snippets and retires the scheduled reads.
#test
{
    let path = tempFilePath("scope-search-results-close-", ".txt")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, "needle one\nneedle two\n")
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    window.showSearch()
    window.searchBox.setText("needle")
    completeViewerSearch(ref host, window)
    window.sendCommandEvent(ViewerCommands.SearchResults)
    let pane = window.searchResults
    host.tickTimer(pane.timer)
    Swag.require(pane.load.isPending() or pane.load.isDone())
    window.sendCommandEvent(ViewerCommands.SearchResults)
    completeResultRows(ref host, pane)
    Swag.require(not pane.isLocallyVisible() and not pane.load.isPending() and not pane.load.isDone())
    Swag.require(pane.loadMatches.isEmpty() and pane.snippets.isEmpty())
    Swag.require(window.searchMatches.count == 2)
}
