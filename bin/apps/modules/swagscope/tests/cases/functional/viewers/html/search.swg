#global private

using Core, Gui, Gui.Testing, Viewers

private func finishPageSearch(host: *HeadlessHost, window: *ViewerWindow)
{
    for 40 where window.searchTimer
    {
        host.fireTimer(window.searchTimer)
    }

    Swag.require(window.searchComplete)
}

// The search reads the page rather than its source: markup never matches, a phrase may cross it,
// an entity is the character it stands for, and case is ignored in every alphabet.
#test
{
    let fileName = tempFilePath("scope-html-search-", ".html")
    defer discard catch File.delete(fileName)
    expect File.writeAllText(fileName, """
<html><head><title>strong</title><style>.gone { display: none }</style></head><body class="strong">
<p>A <strong>bold</strong> claim about caf&eacute;s.</p><p class="gone">bold claim</p><p>ПРИВЕТ, мир</p></body></html>
""")
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, fileName, true)
    window.showSearch()
    let cases: [6] { query: string, count: u64 } = [
        {"strong", 0}, {"bold claim", 1}, {"cafés", 1}, {"&eacute;", 0}, {"привет", 1}, {"gone", 0}]
    for sample in cases
    {
        window.searchBox.setText(sample.query)
        finishPageSearch(ref host, window)
        Swag.require(window.searchMatches.count == sample.count, sample.query)
    }

    window.searchBox.setText("bold claim")
    finishPageSearch(ref host, window)
    let panel = assume cast(*Html.Panel, window.currentView)
    var bounds: Pixel.Math.Rectangle
    Swag.require(panel.view.searchMatchRect(ref bounds) and bounds.width > 40)

    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("b.ld\\s+\\w+")
    finishPageSearch(ref host, window)
    Swag.require(window.searchMatches.count == 1 and window.searchBox.isValid())
    window.searchBox.setText("(")
    finishPageSearch(ref host, window)
    Swag.require(window.searchMatches.isEmpty() and not window.searchBox.isValid())
    window.searchBox.setText("(?:a{128}){128}")
    finishPageSearch(ref host, window)
    Swag.require(window.searchBox.toolTip == appStrings().ui_SearchRegexPatternLimit)
}

// A followed page is the one searched, and Back returns to the passage the link was read in.
#test
{
    let folder = tempFilePath("scope-html-history-", "")
    expect Directory.create(folder, recurse: true)
    defer discard catch Directory.delete(folder, recurse: true)
    let first          = Path.combine(folder, "first.html")
    let second         = Path.combine(folder, "second.html")
    var source: String = "<html><body>"
    for index in 60
    {
        source += Format.toString("<p>Origin passage %.</p>", index)
    }

    source += "<p><a href=\"second.html#end\">Onward</a> <a href=\"absent.html\">Broken</a> <a href=\"#top\">Up</a></p><div style=\"height: 2000px\"></div></body></html>"
    expect File.writeAllText(first, source.toString())
    expect File.writeAllText(second, "<html><body><p>Arrival word</p><div style=\"height: 3000px\"></div><p id=\"end\">Final word</p></body></html>")

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, first, false)
    let panel  = assume cast(*Html.Panel, window.currentView)
    Swag.require(not panel.history.canGoBack())
    window.showSearch()
    window.searchBox.setText("word")
    finishPageSearch(ref host, window)
    Swag.require(window.searchMatches.isEmpty())

    Swag.require(panel.view.findText("Onward"))
    let place = panel.view.readingPosition()
    let left  = panel.followLink("second.html#end")
    Swag.require(left)
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(panel.view.sourceFileName(), second) and panel.history.canGoBack())
    finishPageSearch(ref host, window)
    Swag.require(window.searchMatches.count == 2)

    window.sendCommandEvent("scope.html.back")
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(panel.view.sourceFileName(), first))
    Swag.require(panel.view.readingPosition().sourceByteOffset() == place.sourceByteOffset())
    Swag.require(not panel.history.canGoBack() and panel.history.canGoForward())
    window.sendCommandEvent("scope.html.forward")
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(panel.view.sourceFileName(), second))
    Swag.require(panel.view.readingPosition().sourceByteOffset() != Swag.U64.Max and panel.history.canGoBack())
    window.sendCommandEvent("scope.html.back")
    completeQueuedViewerFile(ref host, window)

    // A destination that is not there says so and changes nothing.
    let explained = panel.followLink("absent.html")
    Swag.require(explained and panel.linkNotice != null and Path.equals(panel.view.sourceFileName(), first))
    Swag.require(not panel.history.canGoBack() and not panel.followLink("https://example.invalid/"))
}
