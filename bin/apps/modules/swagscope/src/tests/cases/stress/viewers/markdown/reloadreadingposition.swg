#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

#[Swag.TestTag("stress")]
#test
{
    let previous = MarkdownText.g_ViewerSettings
    defer MarkdownText.g_ViewerSettings = previous
    MarkdownText.g_ViewerSettings = {}
    var source: String
    for 12_000
    {
        source += "A paragraph of the manuscript remains at the same reading position.\n\n"
    }

    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-reload-%.md", Guid64.random()))
    writeReloadFile(fileName, source)
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    window.searchBox.setText("manuscript")
    for 64 where window.searchTimer != null
    {
        host.fireTimer(window.searchTimer)
    }

    let zoom = assume cast(*MarkdownText.ZoomButton, window.currentInfo!.children[0])
    zoom.applyZoom(150)
    let view = assume cast(*Markdown.View, window.currentView)
    for 64 where view.isLoading()
    {
        host.fireTimers()
    }

    assume cast(*ScrollWnd, view.children[0]).setScrollPos(0, 700)
    for 64 where view.isLoading()
    {
        host.fireTimers()
    }

    let position = assume cast(*ScrollWnd, view.children[0]).scrollPosition()
    Swag.require(position.y > 0)

    source += "The file now contains another paragraph.\n"
    writeReloadFile(fileName, source)
    pollFileWatch(ref host, window)
    Swag.require(window.pendingFile.isEmpty())
    for 8 where window.pendingFile.isEmpty()
    {
        pollFileWatch(ref host, window)
    }

    Swag.require(not window.pendingFile.isEmpty())
    completeQueuedViewerFile(ref host, window)
    for 64 where window.readingState.restoring
    {
        host.fireTimers()
        host.fireTimer(window.fileWatchTimer)
    }

    Swag.require(not window.readingState.restoring)
    Swag.require(window.choices[window.activeChoiceIndex].key == "markdown")
    Swag.require(window.searchBox.text() == "manuscript")
    Swag.require(assume cast(*MarkdownText.ZoomButton, window.currentInfo.children[0]).zoomPercent == 150)
    Swag.require(assume cast(*ScrollWnd, window.currentView!.children[0]).scrollPosition() == position)
    pollFileWatch(ref host, window)
    Swag.require(window.pendingFile.isEmpty())

    // A temporarily missing path leaves the current viewer readable; its return is observed.
    discard expect File.delete(fileName)
    pollFileWatch(ref host, window)
    Swag.require(window.currentView != null and window.pendingFile.isEmpty())
    writeReloadFile(fileName, "Short document.\n")
    for 8 where window.pendingFile.isEmpty()
    {
        pollFileWatch(ref host, window)
    }

    Swag.require(not window.pendingFile.isEmpty())
    completeQueuedViewerFile(ref host, window)

    // Advance the loading poll so the assertion reads the replacement view.
    if window.loadingTimer
    {
        host.fireTimer(window.loadingTimer)
    }

    host.fireTimer(window.fileWatchTimer)
    Swag.require(window.outgoingView == null and not window.readingState.restoring)
    let scroll = assume cast(*ScrollWnd, window.currentView.children[0])
    Swag.require(scroll.scrollPosition().y == 0)
}
