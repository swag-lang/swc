#global private

using Core, Gui, Gui.Testing

// The open list shows authored match text and file offsets while the document remains readable.
#[Swag.TestTag("golden")]
#test
{
    let path = goldenTempFile("Field notes.txt")
    defer discardIsolatedScopeFixture(path)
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
    completeResultRows(ref host, results)
    Swag.require(results.timer == null and results.snippets.count == 4)
    Swag.require(results.lineNumbers.count == 4)
    host.keyPress(.Down)
    host.keyPress(.Return)
    Swag.require(window.searchCountLabel.text() == "2/4" and results.list.isLineSelected(1))
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "search.results.paper")
}

// The result menu shows the selected context length in the active language, with the matched
// text and its clipped line still visible underneath.
#[Swag.TestTag("golden")]
#test
{
    let path = goldenTempFile("Relevé de rivière.txt")
    defer discardIsolatedScopeFixture(path)
    const Source = "La rive garde les traces de la dernière crue. Notre repère est près du chemin. Plus loin, la rivière se divise autour de deux îles.\n"
    discard expect File.writeAllText(path, Source)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false, width: 650, height: 460)
    registerAppStrings(ref host.app.resources)
    expect host.app.setLanguage("fr")
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    completeViewerStatistics(ref host, window)
    window.showSearch()
    window.searchBox.setText("repère")
    completeViewerSearch(ref host, window)
    window.sendCommandEvent(ViewerCommands.SearchResults)
    let results = window.searchResults
    completeResultRows(ref host, results)
    clickScopeContextRadiusWhenShown(ref host, 48)
    host.keyPress(.F10, .Shift)
    host.app.sigFrame.clear()
    host.pumpPostedEvents()
    completeResultRows(ref host, results)
    Swag.require(results.contextReady and results.lineNumbers.count == 1)
    Swag.require(Utf8.startsWith(results.contextLabel.text(), "…") and Utf8.endsWith(results.contextLabel.text(), "…"))

    let row = results.list.listView.surfaceRect()
    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured or not host.capturedPopupMenu()
        {
            return
        }

        let menu = unwrap host.capturedPopupMenu()
        var choices: u32
        for item in menu.items where item and item.rg == .ExclusiveGroup
        {
            let selected = item.name == Format.toString(appStrings().ui_SearchResultContextRadius, 48)
            Swag.require(item.checked == selected)
            choices += 1
        }

        Swag.require(choices == 3)
        deref captured = true
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        assertScopeImageGolden(ref image, "search.results.context.encre")
        Swag.require(host.dismissPopupMenu())
    }

    results.showContextMenu({row.right() - 240, row.bottom()})
    host.app.sigFrame.clear()
    Swag.require(captured)
}

// The projection fills the document with source ranges while retaining Find and the overview.
#[Swag.TestTag("golden")]
#test
{
    let path = goldenTempFile("Observations.txt")
    defer discardIsolatedScopeFixture(path)
    const Source = "Observation log\nBefore sunrise a heron crossed the marsh.\nThe water was still.\nTwo cranes landed by the far bank.\nClouds gathered offshore.\nThe heron returned after sunset.\n"
    discard expect File.writeAllText(path, Source)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 760, height: 500)
    completeViewerStatistics(ref host, window)
    window.showSearch()
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("[a-z]+ (heron|cranes)")
    completeViewerSearch(ref host, window)
    window.sendCommandEvent(ViewerCommands.SearchProjection)
    let pane = window.searchResults
    completeResultRows(ref host, pane)
    window.findNext()
    Swag.require(pane.projected and pane.list.lineCount() == 3 and pane.list.focusIndex == 1)
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "search.results.projection.paper")
}
