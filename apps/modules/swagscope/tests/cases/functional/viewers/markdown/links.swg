#global private

using Core, Gui, Gui.Testing, Viewers

func markdownZoom(window: *ViewerWindow)->*MarkdownText.ZoomButton => assume cast(*MarkdownText.ZoomButton, window.currentInfo!.children[0])

func settleMarkdown(host: *HeadlessHost, zoom: *MarkdownText.ZoomButton)
{
    if zoom.outline!.load.started and not zoom.outline.loaded
    {
        completeViewerBackgroundLoad(host, ref zoom.outline.load)
    }

    completeLoading(host, "the markdown document to load", func|zoom|()->bool => zoom.view.isLoading())

    discard host.render()
}

// A pressed link opens the file it names at the section it names, and a missing target says so.
#test
{
    let folder = Testing.tempFilePath("scope-markdown-links-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let first  = Path.combine(folder, "first.md")
    let second = Path.combine(folder, "second file.md")

    var filler: String
    for _ in 40
    {
        filler += "A paragraph of ordinary prose that gives the section some height on the page.\n\n"
    }

    let origin  = Format.toString("[second](second%%20file.md#far-section)\n\n%## Local part\n\n%", filler, filler)
    let arrival = Format.toString("# Top\n\n%## Far section\n\n%", filler, filler)
    expect File.writeAllText(first, origin)
    expect File.writeAllText(second, arrival)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, first, false)
    let zoom   = markdownZoom(window)
    settleMarkdown(ref host, zoom)

    // A section of the same document can be returned from.
    zoom.followLink("#local-part")
    settleMarkdown(ref host, zoom)
    Swag.require(zoom.view.readingOffset() == Utf8.indexOf(origin, "## Local part"))
    Swag.require(zoom.history.canGoBack())
    zoom.goBack()
    settleMarkdown(ref host, zoom)
    Swag.require(zoom.view.readingOffset() == 0)

    // An absent target explains itself and leaves the document in place.
    zoom.followLink("absent.md")
    Swag.require(zoom.linkNotice != null and Path.equals(window.currentFile, first))
    zoom.followLink("#absent-part")
    Swag.require(zoom.view.readingOffset() == 0)

    // The first block holds only the link: the pointer comes down the column until it meets it.
    let page   = zoom.view.surfaceRect()
    let column = zoom.view.columnGeometry()
    var point  = Math.Point{page.x + column.x + 12, page.y}
    zoom.view.surface!.surfaceToScreen(ref point)
    while not (host.mouseTargetAt(point) is Markdown.InlineView)
    {
        point.y += 4
        Swag.require(point.y < page.bottom())
    }

    point.y += 8
    host.click(point)
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(window.currentFile, second))
    let opened = markdownZoom(window)
    settleMarkdown(ref host, opened)
    Swag.require(opened.view.readingOffset() == Utf8.indexOf(arrival, "## Far section"))

    // Alt Left returns to the document left, and Alt Right undoes the return.
    opened.view.setFocus()
    host.keyPress(.Left, .Alt)
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(window.currentFile, first))
    let returned = markdownZoom(window)
    settleMarkdown(ref host, returned)
    Swag.require(returned.view.readingOffset() == 0 and not returned.history.canGoForward())
    window.sendCommandEvent(ViewerCommands.Forward)
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(window.currentFile, second) and window.linkHistory.canGoBack())

    // The side button of the mouse is the same request.
    host.click(point, .XButton1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(window.currentFile, first))
}

// An HTML page opens a Markdown section, and the return finds the page and its own history again.
#test
{
    let folder = Testing.tempFilePath("scope-html-links-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let first  = Path.combine(folder, "first.html")
    let second = Path.combine(folder, "second.html")
    let notes  = Path.combine(folder, "notes.md")
    var filler: String
    for _ in 40
    {
        filler += "A paragraph of ordinary prose that gives the section some height on the page.\n\n"
    }

    let source = Format.toString("# Top\n\n%## Far section\n\n%", filler, filler)
    expect File.writeAllText(first, "<html><body><p>First page</p></body></html>")
    expect File.writeAllText(second, "<html><body><p>Second page</p></body></html>")
    expect File.writeAllText(notes, source)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, first, false)
    let page   = assume cast(*Html.Panel, window.currentView)
    Swag.require(page.followLink("second.html"))
    completeQueuedViewerFile(ref host, window)
    Swag.require(page.followLink("notes.md#far-section"))
    completeQueuedViewerFile(ref host, window)
    let zoom = markdownZoom(window)
    settleMarkdown(ref host, zoom)
    Swag.require(zoom.view.readingOffset() == Utf8.indexOf(source, "## Far section"))

    zoom.view.setFocus()
    host.keyPress(.Left, .Alt)
    completeQueuedViewerFile(ref host, window)
    let returned = assume cast(*Html.Panel, window.currentView)
    Swag.require(Path.equals(returned.view.sourceFileName(), second) and returned.history.canGoBack())
    returned.view.setFocus()
    host.keyPress(.Left, .Alt)
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(returned.view.sourceFileName(), first))
}

// The lens finds the way back by ordinary words, and by its command name in the console. It offers
// it at rest while it leads somewhere.
func requireLensBack(window: *ViewerWindow, disabled: bool)
{
    let named = Format.toString(">%", ViewerCommands.DocumentBack)
    for query in ["", "return", "file.goBack", ">back", named.toString()]
    {
        window.lens.open(query)
        var found = false
        for section in window.lens.results.sections
        {
            for ref entry in section!.entries
            {
                Swag.require(entry.commandId() != "scope.markdown.back", "one way back is enough")
                if entry.id != ViewerCommands.DocumentBack and entry.bindId != ViewerCommands.DocumentBack
                {
                    continue
                }

                Swag.require(entry.disabled == disabled)
                found = true
            }
        }

        Swag.require(found == (query.count != 0 or not disabled), query)
        window.lens.close()
    }
}

// In a grid, a document returns where it was left before the keys reach the neighbouring view.
#test
{
    let folder = Testing.tempFilePath("scope-grid-links-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let first  = Path.combine(folder, "first.md")
    let second = Path.combine(folder, "second.md")
    expect File.writeAllText(first, "[second](second.md)\n")
    expect File.writeAllText(second, "# Second\n")

    var host: HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("txt/sample.txt"), first], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    workspace.selectView(1)
    let window = workspace.activeDocument()
    Swag.require(not window.canStepReading(-1))
    markdownZoom(window).followLink("second.md")
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(window.currentFile, second) and scene.views.count == 2)

    let state = window.sendComputeCommandStateEvent(ViewerCommands.DocumentBack)
    Swag.require(not state.hidden and not state.disabled and not state.shortcut.isEmpty())
    requireLensBack(window, disabled: false)
    window.currentView!.setFocus()
    host.keyPress(.Left, .Alt)
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(window.currentFile, first) and scene.active == 1)
    requireLensBack(window, disabled: true)

    // Nothing is left behind this document: the key goes to the neighbour again.
    window.currentView.setFocus()
    host.keyPress(.Left, .Alt)
    Swag.require(scene.active == 0)
}
