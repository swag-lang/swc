#global private

using Core, Gui, Gui.Testing, Viewers

internal func completeResultRows(host: *HeadlessHost, pane: *ViewerSearchResults)
{
    Threading.waitUntil("the reads of the search results to end", func|host, pane|()->bool
    {
        if pane.timer
        {
            host.fireTimer(pane.timer)
        }

        return pane.timer == null
    })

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

    window.lens.open(Format.toString(">%", appStrings().cmd_GoToSearchMatch))
    Swag.require(window.lens.chosenEntry()!.commandId() == ViewerCommands.SearchMatch)
    window.lens.close()
    window.sendCommandEvent(ViewerCommands.SearchMatch, ["match: invalid"])
    Swag.require(window.searchIndex == 0)
    window.sendCommandEvent(ViewerCommands.SearchMatch, ["match:", "2"])
    Swag.require(not pane.isLocallyVisible() and window.searchIndex == 1)
}

// The map spans the full source even when there are large gaps. An occupied interval reveals its
// first row while an empty interval leaves the current match in place.
#test
{
    let path = tempFilePath("scope-search-results-overview-", ".txt")
    defer discard catch File.delete(path)
    var source: String
    source += "needle\n"
    for _ in 100
    {
        source += "A line between the two matches.\n"
    }

    let last = source.count
    source += "needle\nneedle\n"
    discard expect File.writeAllText(path, source)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false, width: 640)
    window.showSearch()
    window.searchBox.setText("needle")
    completeViewerSearch(ref host, window)
    window.sendCommandEvent(ViewerCommands.SearchResults)
    let pane = window.searchResults
    completeResultRows(ref host, pane)
    discard host.render(window)

    let overview = pane.overview
    let rect     = overview.surfaceRect()
    let lastBar  = overview.count - 1
    Swag.require(overview.isLocallyVisible() and overview.fileSize == source.count)
    Swag.require(overview.count <= ViewerSearchOverview.MaxBars and overview.bars[0].count == 1)
    Swag.require(overview.maximum == 2 and overview.bars[lastBar].count == 2)
    Swag.require(overview.bars[lastBar].firstRow == 1 and pane.list.lineCount() == 3)
    Swag.require(overview.selected == 0 and window.searchIndex == 0)

    host.click(rect.center())
    Swag.require(window.searchIndex == 0)
    let inset = overview.themeMetrics().list_Padding
    host.click({rect.right() - inset - 1, rect.vertCenter()})
    Swag.require(overview.selected == last and window.searchIndex == 1)
    Swag.require(window.searchMatch == last and pane.list.isLineSelected(1))
    host.keyPress(.Down)
    host.keyPress(.Return)
    Swag.require(window.searchIndex == 2 and overview.selected == last + 7)

    host.keyPress(.Escape)
    Swag.require(not overview.isLocallyVisible() and overview.count == 0)
    Swag.require(window.searchMatches.count == 3)
}

// Indexed order distinguishes duplicates and overlapping ranges. Binning does not overflow
// for very large sources, including an empty match positioned at the last byte boundary.
#test
{
    let path = tempFilePath("scope-search-results-overview-bounds-", ".txt")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, "a")
    var host: HeadlessHost
    let window   = framedViewerWindow(ref host, path, false)
    let overview = window.searchResults.overview
    let size     = Swag.U64.Max
    let matches  = [
        Viewer.SearchMatch{offset: 3, length: 6},
        Viewer.SearchMatch{offset: 3, length: 6},
        Viewer.SearchMatch{offset: 4, length: 2},
        Viewer.SearchMatch{offset: size, length: 0}]
    overview.setMatches(size, {3, size}, matches)
    Swag.require(overview.count == ViewerSearchOverview.MaxBars)
    Swag.require(overview.maximum == 3 and overview.bars[0].firstRow == 0)
    Swag.require(overview.bars[0].count == 3 and overview.bars[127].firstRow == 3)
    Swag.require(overview.bars[127].count == 1)
    Swag.require(overview.range.offset == 3 and overview.range.length == size - 3)
}

// A projection reuses the result index while the original editor keeps its viewport. Ctrl Page
// and Find navigate the projection, and Enter opens the exact source occurrence again.
#test
{
    for extension in [".txt", ".swg"]
    {
        let path = tempFilePath("scope-search-results-projection-", extension)
        defer discard catch File.delete(path)
        var source = String.from("// needle at the start\n")
        for index in 160
        {
            source += index < 20 ? "// needle between results\n" : "// a line between results\n"
        }

        let last = source.count + 3
        source += "// needle at the end\n"
        discard expect File.writeAllText(path, source)

        var host:   HeadlessHost
        let window = framedViewerWindow(ref host, path, false, width: 720, height: 1100)
        let view   = unwrap window.currentView
        var editor: *RichEditCtrl
        if view is Code.Panel as code
        {
            editor = code.editor
        }
        else
        {
            editor = (assume cast(*PlainText.Panel, view)).editor
        }

        window.showSearch()
        window.searchBox.setText("needle")
        completeViewerSearch(ref host, window)
        Swag.require(window.searchMatches.count == 22)
        let duplicate = window.searchMatches[0]
        window.searchMatches.insertAt(1, duplicate)

        discard host.render(window)
        editor.setScrollPosition({0, editor.lineHeight() * 60})
        discard host.render(window)
        let origin = editor.scrollPosition()
        Swag.require(origin.y > 0)

        window.sendCommandEvent(ViewerCommands.SearchProjection)
        let pane = window.searchResults
        discard host.render(window)
        completeResultRows(ref host, pane)
        Swag.require(pane.projected and pane.parent == window.documentPanel and not view.isLocallyVisible())
        Swag.require(pane.list.listView.hasFocus() and pane.list.lineCount() == 23)
        let first   = pane.list.firstVisibleLineIndex()
        let visible = pane.list.lastVisibleLineIndex() + 1
        Swag.require(visible > 16 and first == 0 and pane.snippets.count == visible,
                     Format.toString("Projected rows start at %, end at %, and have % excerpts (result height %, list height %).",
                                     first,
                                     visible,
                                     pane.snippets.count,
                                     pane.position.height,
                                     pane.list.position.height))
        Swag.require(pane.lineNumbers[0] == 1 and pane.lineNumbers[1] == 1)
        Swag.require(window.searchMatches[0].offset == window.searchMatches[1].offset)
        window.findNext()
        Swag.require(pane.list.focusIndex == 1 and
                     window.searchIndex == 0 and
                     window.searchCountLabel.text() == "2/23")
        host.keyPress(.PageDown, .Control)
        Swag.require(editor.scrollPosition() == origin)

        host.keyPress(.Escape)
        completeResultRows(ref host, pane)
        Swag.require(not pane.projected and not pane.isLocallyVisible() and pane.parent == window.searchBar)
        Swag.require(view.isLocallyVisible() and window.currentView == view and editor.scrollPosition() == origin)
        Swag.require(window.searchBox.hasFocus() and pane.snippets.isEmpty())
        Swag.require(window.searchCountLabel.text() == "1/23")

        window.sendCommandEvent(ViewerCommands.SearchProjection)
        window.resize(800, 550)
        discard host.render(window)
        Swag.require(pane.surfaceRect() == window.documentPanel.surfaceRect())
        Swag.require(pane.list.surfaceRect().y >= window.searchBar.surfaceRect().bottom())
        window.findPrevious()
        completeResultRows(ref host, pane)
        Swag.require(pane.list.focusIndex == 22 and window.searchIndex == 0 and pane.lineNumbers[22] == 162)
        host.keyPress(.Return)
        completeResultRows(ref host, pane)
        Swag.require(not pane.projected and view.isLocallyVisible() and window.searchIndex == 22)
        Swag.require(window.searchMatch == last)
        Swag.require(window.viewerFocusTarget()?.hasFocus() orelse false)
        Swag.require((expect File.readAllText(path)) == source)
    }
}

// Query changes and source replacement remove the projection before it can expose a stale row.
#test
{
    let path        = tempFilePath("scope-search-projection-old-", ".txt")
    let replacement = tempFilePath("scope-search-projection-new-", ".txt")
    defer discard catch File.delete(path)
    defer discard catch File.delete(replacement)
    discard expect File.writeAllText(path, "needle here\nother there\n")
    discard expect File.writeAllText(replacement, "new source\n")

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    window.showSearch()
    window.searchBox.setText("needle")
    completeViewerSearch(ref host, window)
    window.sendCommandEvent(ViewerCommands.SearchProjection)
    let pane = window.searchResults
    host.tickTimer(pane.timer)
    Swag.require(pane.projected and pane.list.lineCount() == 1)

    window.searchBox.setText("other")
    completeViewerSearch(ref host, window)
    completeResultRows(ref host, pane)
    Swag.require(not pane.projected and not pane.isLocallyVisible() and pane.snippets.isEmpty())
    Swag.require(window.currentView?.isLocallyVisible() orelse false)

    window.sendCommandEvent(ViewerCommands.SearchProjection)
    completeResultRows(ref host, pane)
    Swag.require(pane.projected and pane.snippets.count == 1 and pane.snippets[0] == "other")
    expect File.move(path, replacement)
    window.findNext()
    completeResultRows(ref host, pane)
    Swag.require(pane.unavailable and not pane.projected and not pane.isLocallyVisible())
    Swag.require(pane.list.lineCount() == 0 and pane.lineNumbers.isEmpty() and pane.snippets.isEmpty())
    Swag.require(window.currentView?.isLocallyVisible() orelse false)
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
    for _ in 48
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
    Swag.require(pane.lineNumbers.count == 3 and pane.lineNumbers[1] == 2)
    Swag.require(pane.list.focusIndex == 1 and pane.list.listView.hasFocus() and window.searchIndex == 0)
    Swag.require(window.searchMatches[1].offset == 2 + Viewer.sourceByteCount(Prefix, .Utf16Le))

    host.keyPress(.Return)
    Swag.require(pane.contextReady and window.searchMatch == window.searchMatches[1].offset)
    Swag.require(pane.list.listView.hasFocus() and window.searchCountLabel.text() == "2/3")
    host.keyPress(.Down)
    Swag.require(pane.list.focusIndex == 2 and not pane.contextLabel.isLocallyVisible())

    host.clickPopupMenuItemWhenShown(ViewerSearchResults.ContextCommand)
    pane.showContextMenu({60, 60})
    host.pumpPostedEvents()
    completeResultRows(ref host, pane)
    Swag.require(pane.contextLabel.text() == "Anchor end")
    Swag.require(window.searchIndex == 1 and pane.list.focusIndex == 2)
    host.keyPress(.Escape)
    completeResultRows(ref host, pane)
    Swag.require(not pane.isLocallyVisible() and
                 not pane.contextLabel.isLocallyVisible() and
                 window.searchBox.hasFocus())
}

// A wide Code line keeps supplementary characters whole at each context length. Changing the
// length leaves focus and numbering intact, and closing drops any new request.
#test
{
    let path = tempFilePath("scope-search-wide-context-", ".swg")
    defer discard catch File.delete(path)
    var source: String
    for _ in 80
    {
        source += "🌊"
    }

    source += "LneedleR"
    for _ in 80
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

    let checkContext = func|pane|(radius: u64)
    {
        let context = pane.contextLabel.text()
        Swag.require(pane.contextReady and Utf8.startsWith(context, "…🌊") and Utf8.endsWith(context, "𐐷…"))
        Swag.require(Utf8.contains(context, "🌊LneedleR𐐷") and not Utf8.contains(context, "\uFFFD"))
        Swag.require(Utf8.countRunes(context) == 2 * radius + 6 + 2)
        Swag.require(pane.contextLabel.toolTip == context)
    }

    checkContext(24)
    let numbered = pane.lineCursor.offset
    let match    = window.searchIndex
    registerAppStrings(ref host.app.resources)
    expect host.app.setLanguage("fr")
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    Swag.require(Format.toString(appStrings().ui_SearchResultContextRadius, 12) == "12 caractères de chaque côté")

    clickScopeContextRadiusWhenShown(ref host, 12)
    host.keyPress(.F10, .Shift)
    host.app.sigFrame.clear()
    host.pumpPostedEvents()
    completeResultRows(ref host, pane)
    checkContext(12)
    Swag.require(window.sendComputeCommandStateEvent(ViewerSearchResults.ContextCommand).accepted)
    window.lens.open(Format.toString(">%", Format.toString(appStrings().ui_SearchResultContextRadius, 48)))
    let choice = unwrap window.lens.chosenEntry()
    Swag.require(choice.commandId() == ViewerSearchResults.ContextCommand and
                 choice.arguments.count == 1 and
                 choice.arguments[0] == "radius: 48")
    window.lens.close()
    window.sendCommandEvent(ViewerSearchResults.ContextCommand, ["radius:", "24"])
    completeResultRows(ref host, pane)
    checkContext(24)
    window.sendCommandEvent(ViewerSearchResults.ContextCommand, ["radius: 7"])
    checkContext(24)
    window.sendCommandEvent(ViewerSearchResults.ContextCommand, ["radius: 12"])
    completeResultRows(ref host, pane)
    checkContext(12)

    host.keyPress(.Return, .Control)
    host.keyPress(.Return, .Control)
    host.tickTimer(pane.timer)
    Swag.require(pane.loadContext.radius == 12 and (pane.load.isPending() or pane.load.isDone()))
    clickScopeContextRadiusWhenShown(ref host, 48)
    pane.showContextMenu({60, 60})
    host.app.sigFrame.clear()
    host.pumpPostedEvents()
    Swag.require(not pane.contextReady and pane.contextLabel.toolTip.isEmpty())
    completeResultRows(ref host, pane)
    checkContext(48)
    Swag.require(pane.lineCursor.offset == numbered and pane.lineNumbers[0] == 1)
    Swag.require(pane.list.focusIndex == 0 and pane.list.listView.hasFocus() and window.searchIndex == match)

    host.keyPress(.Return, .Control)
    host.keyPress(.Return, .Control)
    host.tickTimer(pane.timer)
    Swag.require(pane.loadContextIndex == 0 and pane.loadContext.radius == 48)
    Swag.require(pane.load.isPending() or pane.load.isDone())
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

    clickScopeContextRadiusWhenShown(ref host, 48)
    pane.showContextMenu({60, 60})
    host.app.sigFrame.clear()
    host.pumpPostedEvents()
    expect File.move(path, replacement)
    completeResultRows(ref host, pane)
    Swag.require(pane.unavailable and not pane.contextReady and not pane.contextLabel.isLocallyVisible())
    Swag.require(pane.contextLabel.text().count == 0 and pane.snippets.isEmpty() and pane.list.lineCount() == 0)
}

// Whole-file numbering keeps CR, LF and CRLF consistent across source encodings and read
// budgets. A cut between CR and LF must not count twice, and EOF can start the last empty line.
#test
{
    const Prefixes = ["", "a", "a\r", "a\r", "a\rb\r", "a\rb\r\n", "a\rb\r\nc\n", "a\rb\r\nc\né\r"]
    const Expected = [1_u64, 1, 2, 2, 2, 3, 4, 5]
    for encoding in [Text.Encoding.Utf8, .Utf16Le, .Utf16Be, .Utf32Le, .Utf32Be, .Windows1252]
    {
        let path = tempFilePath("scope-search-line-breaks-", ".txt")
        defer discard catch File.delete(path)
        let bytes = expect Text.encode(Prefixes[Prefixes.count - 1], encoding, includeBom: true)
        expect File.writeAllBytes(path, bytes.toSlice())

        var offsets: Array!{u64}
        for prefix in Prefixes
        {
            let prefixBytes = expect Text.encode(prefix, encoding, includeBom: true)
            offsets.add(prefixBytes.count)
        }

        var source = expect File.open(path, .Open, .Read, .ReadWrite | .Delete)
        let first  = expect Viewer.readLineNumbers(ref source, bytes.count, encoding, offsets.toSlice(), {}, offsets[4])
        Swag.require(first.cursor.offset == offsets[4] and first.cursor.pendingCr)
        Swag.require(first.numbers.count == 5 and first.numbers[4] == 2)

        var cursor  = first.cursor
        var numbers = first.numbers
        for _ in 32 where numbers.count < offsets.count
        {
            let batch = expect Viewer.readLineNumbers(ref source, bytes.count, encoding, offsets.toSlice()[numbers.count to], cursor, 2 * Text.unitSize(encoding))
            Swag.require(batch.cursor.offset > cursor.offset and batch.cursor.offset - cursor.offset <= 2 * Text.unitSize(encoding))
            cursor = batch.cursor
            numbers.add(batch.numbers.toSlice())
        }

        Swag.require(numbers.count == Expected.count and cursor.offset == bytes.count)
        for expected, index in Expected
        {
            Swag.require(numbers[index] == expected)
        }
    }
}

// Scrolling forward numbers additional UTF-32 rows. Scrolling back reuses those answers
// even though visible snippets come from a different batch.
#test
{
    let path = tempFilePath("scope-search-numbered-batches-", ".txt")
    defer discard catch File.delete(path)
    var source: String
    for index in 48
    {
        source += "Ċč needle needle"
        if index + 1 < 48
        {
            switch index % 3
            {
            case 0: source += "\r"
            case 1: source += "\r\n"
            case 2: source += "\n"
            }
        }
    }

    let bytes = expect Text.encode(source, .Utf32Le, includeBom: true)
    expect File.writeAllBytes(path, bytes.toSlice())

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    window.showSearch()
    window.searchBox.setText("needle")
    completeViewerSearch(ref host, window)
    Swag.require(window.searchMatches.count == 96)
    let pane = window.searchResults
    Swag.require(pane.lineOffsets.isEmpty() and pane.lineNumbers.isEmpty())

    window.sendCommandEvent(ViewerCommands.SearchResults)
    completeResultRows(ref host, pane)
    Swag.require(pane.snippets.count and pane.lineNumbers.count < window.searchMatches.count)
    Swag.require(pane.lineNumbers[0] == 1 and pane.lineNumbers[1] == 1 and pane.lineNumbers[2] == 2)

    pane.list.ensureVisibleLine(95)
    completeResultRows(ref host, pane)
    Swag.require(pane.lineNumbers.count == 96 and pane.lineNumbers[94] == 48 and pane.lineNumbers[95] == 48)
    let furthest = pane.lineCursor.offset
    Swag.require(furthest == window.searchMatches[95].offset)

    pane.list.ensureVisibleLine(0)
    completeResultRows(ref host, pane)
    Swag.require(pane.first == 0 and pane.lineNumbers[0] == 1 and pane.lineCursor.offset == furthest)
}

// A distant result can show its snippet before its line number. Closing cancels the numbered
// prefix, and a replacement during a renewed scan invalidates that version's entire index.
#[Swag.TestTag("stress")]
#test
{
    let path        = tempFilePath("scope-search-numbered-distant-", ".txt")
    let replacement = tempFilePath("scope-search-numbered-replacement-", ".txt")
    defer discard catch File.delete(path)
    defer discard catch File.delete(replacement)
    const Far = 8 * ViewerSearchResults.LineReadBudget
    var file = expect File.open(path, .CreateNew, .Write, .Read)
    for _ in 512
    {
        expect file.writeAll(cast([..] const u8, "Text for the UTF-8 probe.\n"))
    }

    discard expect file.seek(.Begin, Far)
    expect file.writeAll(cast([..] const u8, "needle"))
    file.close()
    discard expect File.writeAllText(replacement, "replaced\n")

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    Swag.require(window.currentView is Viewers.PlainText.Panel)
    window.showSearch()

    // Use a completed result index so this test isolates on-demand file numbering.
    window.searchMatches.add({offset: Far, length: 6})
    window.searchComplete        = true
    window.searchResults.version = window.fileWatch.current.version

    window.sendCommandEvent(ViewerCommands.SearchResults)
    let pane = window.searchResults
    Threading.waitUntil("the snippet of the result", func|host = ref host, pane|()->bool
    {
        host.fireTimer(pane.timer)
        return not pane.snippets.isEmpty()
    })

    Swag.require(pane.snippets.count == 1 and pane.snippets[0] == "needle")
    Swag.require(pane.lineNumbers.isEmpty() and pane.loadLineEnd == 1)
    Threading.waitUntil("the line numbering to start", func|host = ref host, pane|()->bool
    {
        host.fireTimer(pane.timer)
        return pane.lineCursor.offset != 0
    })

    Swag.require(pane.lineCursor.offset == ViewerSearchResults.LineReadBudget and pane.lineNumbers.isEmpty())
    Swag.require(pane.load.isPending() or pane.load.isDone())

    window.sendCommandEvent(ViewerCommands.SearchResults)
    completeResultRows(ref host, pane)
    Swag.require(pane.lineOffsets.isEmpty() and pane.lineNumbers.isEmpty() and pane.lineCursor.offset == 0)
    Swag.require(not pane.load.isPending() and not pane.load.isDone())

    window.sendCommandEvent(ViewerCommands.SearchResults)
    Threading.waitUntil("the snippet of the result", func|host = ref host, pane|()->bool
    {
        host.fireTimer(pane.timer)
        return not pane.snippets.isEmpty()
    })

    Swag.require(pane.snippets.count == 1 and pane.lineNumbers.isEmpty())
    expect File.move(path, replacement)
    completeResultRows(ref host, pane)
    Swag.require(pane.unavailable and pane.snippets.isEmpty() and pane.list.lineCount() == 0)
    Swag.require(pane.lineOffsets.isEmpty() and pane.lineNumbers.isEmpty())
}
