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

// Inspecting one UTF-16 result preserves the focused row and the document's current match.
#test
{
    let path = tempFilePath("scope-search-context-", ".txt")
    defer discard catch File.delete(path)
    const Prefix = "Anchor one\r\n<café🎵> "
    let source = Format.toString("%anchor βeta\r\nAnchor end\r\n", Prefix)
    let bytes  = expect Text.encode(source, .Utf16Le, includeBom: true)
    expect File.writeAllBytes(path, bytes.toSlice())

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false, width: 640)
    window.showSearch()
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("anchor")
    completeViewerSearch(ref host, window)
    window.sendCommandEvent(ViewerCommands.SearchResults)
    let pane = window.searchResults
    completeResultRows(ref host, pane)
    Swag.require(not pane.contextLabel.isLocallyVisible())
    let collapsedHeight = pane.position.height

    host.keyPress(.Down)
    host.keyPress(.Return, .Control)
    completeResultRows(ref host, pane)
    Swag.require(pane.contextReady and pane.contextLabel.isLocallyVisible())
    discard host.render(window)
    Swag.require(pane.position.height > collapsedHeight and pane.contextLabel.position.y >= pane.list.position.bottom())
    Swag.require(pane.contextLabel.text() == "<café🎵> anchor βeta")
    Swag.require(pane.list.focusIndex == 1 and pane.list.listView.hasFocus() and window.searchIndex == 0)
    Swag.require(window.searchMatches[1].offset == 2 + Viewer.sourceByteCount(Prefix, .Utf16Le))

    host.keyPress(.Return)
    Swag.require(pane.contextReady and window.searchMatch == window.searchMatches[1].offset)
    Swag.require(pane.list.listView.hasFocus() and window.searchCountLabel.text() == "2/3")
    host.keyPress(.Down)
    Swag.require(pane.list.focusIndex == 2 and not pane.contextLabel.isLocallyVisible())

    host.clickPopupMenuItemWhenShown(ViewerSearchResults.ContextCommand)
    pane.showContextMenu({60, 60})
    completeResultRows(ref host, pane)
    Swag.require(pane.contextLabel.text() == "Anchor end")
    Swag.require(window.searchIndex == 1 and pane.list.focusIndex == 2)
    host.keyPress(.Escape)
    completeResultRows(ref host, pane)
    Swag.require(not pane.isLocallyVisible() and
                 not pane.contextLabel.isLocallyVisible() and
                 window.searchBox.hasFocus())
}

// A wide Code line marks both clipped sides and keeps supplementary characters whole. Closing
// during a new context request drops both the request and its presentation.
#test
{
    let path = tempFilePath("scope-search-wide-context-", ".swg")
    defer discard catch File.delete(path)
    var source: String
    for 80
    {
        source += "🌊"
    }

    source += "LneedleR"
    for 80
    {
        source += "𐐷"
    }

    source += "\r\n"
    let bytes = expect Text.encode(source, .Utf16Be, includeBom: true)
    expect File.writeAllBytes(path, bytes.toSlice())

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 640)
    window.showSearch()
    window.searchBox.setText("needle")
    completeViewerSearch(ref host, window)
    window.sendCommandEvent(ViewerCommands.SearchResults)
    let pane = window.searchResults
    completeResultRows(ref host, pane)
    host.keyPress(.Return, .Control)
    completeResultRows(ref host, pane)

    let context = pane.contextLabel.text()
    Swag.require(pane.contextReady and Utf8.startsWith(context, "…🌊") and Utf8.endsWith(context, "𐐷…"))
    Swag.require(Utf8.contains(context, "🌊LneedleR𐐷") and not Utf8.contains(context, "\uFFFD"))
    Swag.require(Utf8.countRunes(context) == 2 * 24 + 6 + 2)

    host.keyPress(.Return, .Control)
    host.keyPress(.Return, .Control)
    host.tickTimer(pane.timer)
    Swag.require(pane.loadContextIndex == 0 and (pane.load.isPending() or pane.load.isDone()))
    window.sendCommandEvent(ViewerCommands.SearchResults)
    completeResultRows(ref host, pane)
    Swag.require(not pane.contextLabel.isLocallyVisible() and not pane.contextReady)
    Swag.require(pane.contextLabel.text().count == 0 and not pane.load.isDone() and not pane.load.isPending())
}

// A context-only request applies the same version gate as a batch of visible snippets.
#test
{
    let path        = tempFilePath("scope-search-context-stale-", ".txt")
    let replacement = tempFilePath("scope-search-context-replacement-", ".txt")
    defer discard catch File.delete(path)
    defer discard catch File.delete(replacement)
    discard expect File.writeAllText(path, "old needle context\n")
    discard expect File.writeAllText(replacement, "new needle context\n")

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    window.showSearch()
    window.searchBox.setText("needle")
    completeViewerSearch(ref host, window)
    window.sendCommandEvent(ViewerCommands.SearchResults)
    let pane = window.searchResults
    completeResultRows(ref host, pane)
    Swag.require(pane.snippets.count == 1 and pane.snippets[0] == "needle")

    host.keyPress(.Return, .Control)
    expect File.move(path, replacement)
    completeResultRows(ref host, pane)
    Swag.require(pane.unavailable and not pane.contextReady and not pane.contextLabel.isLocallyVisible())
    Swag.require(pane.contextLabel.text().count == 0 and pane.snippets.isEmpty() and pane.list.lineCount() == 0)
}
