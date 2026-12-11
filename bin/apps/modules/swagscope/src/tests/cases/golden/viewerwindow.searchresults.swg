#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing

// The open list shows authored match text and file offsets while the document remains readable.
#[Swag.TestTag("golden")]
#test
{
    let path = goldenTempFile("Field notes.txt")
    defer discard catch File.delete(path)
    const Source = """
Lake survey

The north shore comes into view from the trail.
At noon the east shore shelters three boats.
The south shore is quiet by evening.
The west shore is steep beyond the landing.

The survey continues tomorrow.
"""
    discard expect File.writeAllText(path, Source)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 840, height: 680)
    completeViewerStatistics(ref host, window)
    window.showSearch()
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("[a-z]+ shore")
    completeViewerSearch(ref host, window)
    Swag.require(window.searchMatches.count == 4)

    window.sendCommandEvent(ViewerCommands.SearchResults)
    let results = window.searchResults
    for 4_096 where results.timer
    {
        host.fireTimer(results.timer)
        if results.timer
        {
            Threading.Thread.sleep(1_ms)
        }
    }

    Swag.require(results.timer == null and results.snippets.count == 4)
    Swag.require(results.lineNumbers.count == 4)
    host.keyPress(.Down)
    host.keyPress(.Return)
    Swag.require(window.searchCountLabel.text() == "2/4" and results.list.isLineSelected(1))
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "search.results.paper")
}
