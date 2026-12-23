#global private

using Core, Gui, Viewers

// Word, OpenDocument Text and Rich Text documents are searched as they read: a match is counted,
// brought into view and highlighted, however far it is in a long document.
#test
{
    for name in ["docx/christmas-carol.docx", "odt/christmas-carol.odt", "rtf/christmas-carol.rtf"]
    {
        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, scopeTestFixturePath(name), false, 900, 600)
        Swag.require(window.searchBox.isEnabled(), name)
        window.showSearch()
        window.searchBox.setText("tiny tim")
        completeDocumentSearch(ref host, window)
        Swag.require(window.searchComplete and window.searchMatches.count == 22, name)

        for match, index in window.searchMatches where index
        {
            Swag.require(match.length == 8 and match.offset > window.searchMatches[index - 1].offset, name)
        }

        window.findNext()
        var bounds: Pixel.Math.Rectangle
        let session = ref window.instances[window.activeChoiceIndex]
        Swag.require(session.searchBounds!(window.searchMatches[0], ref bounds) and bounds.width > 20, name)
        Swag.require(bounds.y >= 0 and bounds.bottom() <= 600, name)
    }
}

private func completeDocumentSearch(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    for 200 where window.searchTimer
    {
        host.fireTimer(window.searchTimer)
    }
}
