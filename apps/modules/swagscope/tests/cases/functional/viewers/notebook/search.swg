#global private

using Core, Gui, Pixel, Viewers

private func completeNotebookSearch(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    let panel = assume cast(*Notebook.Panel, window.currentView)
    drainViewerSearch(host, window)

    Swag.require(window.searchTimer == null and window.searchComplete)
    completeLoading(host, "the notebook to load", func|panel|()->bool => panel.markdown!.isLoading())
}

private func searchNotebook(host: *Testing.HeadlessHost, window: *ViewerWindow, query: string)
{
    window.showSearch()
    window.searchBox.setText(query)
    completeNotebookSearch(host, window)
}

private func markedMatch(window: *ViewerWindow)->Math.Rectangle
{
    var bounds: Math.Rectangle
    Swag.require(window.instances[window.activeChoiceIndex].searchBounds!(window.searchMatches[window.searchIndex], ref bounds))
    Swag.require(bounds.width > 4 and bounds.y >= 0 and bounds.bottom() <= 600)
    return bounds
}

private func finishNotebookLoad(host: *Testing.HeadlessHost, panel: *Notebook.Panel)
{
    while panel.load.isPending()
    {
        panel.load.task.wait()
        host.pump()
    }
}

// Cell sources, saved text and errors are found in reading order, and the search follows the wording
// of the notebook when its language changes.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ipynb/field-notes.ipynb"), false)
    let panel  = assume cast(*Notebook.Panel, window.currentView)
    Swag.require(window.searchBox.isEnabled())
    searchNotebook(ref host, window, "north")
    Swag.require(window.searchMatches.count >= 2 and window.searchCountLabel.text().count)
    let count = window.searchMatches.count
    let first = markedMatch(window)
    for index in 1 until count
    {
        window.findNext()
        let before = window.searchMatches[index - 1]
        let match  = window.searchMatches[index]
        Swag.require(match.major > before.major or (match.major == before.major and match.offset > before.offset))
        discard markedMatch(window)
    }

    window.findNext()
    Swag.require(window.searchIndex == 0 and markedMatch(window).width == first.width)
    window.findPrevious()
    Swag.require(window.searchIndex == count - 1)
    window.searchBox.setText("")
    var bounds: Math.Rectangle
    Swag.require(not panel.markdown!.searchMatchRect(ref bounds))

    searchNotebook(ref host, window, "ValueError")
    Swag.require(window.searchMatches.count >= 1)
    discard markedMatch(window)
    window.setSearchOption(ViewerCommands.RegularExpression)
    searchNotebook(ref host, window, "[0-9]+\\.[0-9],[0-9]+")
    Swag.require(window.searchMatches.count >= 1)
    window.setSearchOption(ViewerCommands.RegularExpression)

    searchNotebook(ref host, window, Notebook.texts().ui_Output)
    Swag.require(not window.searchMatches.isEmpty())
    window.applyTheme(cast(u32, AppearanceTheme.Light))
    host.pump()
    discard markedMatch(window)

    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    finishNotebookLoad(ref host, panel)
    completeNotebookSearch(ref host, window)
    Swag.require(window.searchQuery == "Output" and window.searchMatches.isEmpty())
    searchNotebook(ref host, window, Notebook.texts().ui_Output)
    Swag.require(not window.searchMatches.isEmpty())
}

private func longNotebook(cells: u64)->String
{
    var source: String = "{\"nbformat\":4,\"metadata\":{},\"cells\":["
    for index in cells
    {
        source += index ? "," : ""
        source += Format.toString("""{"cell_type":"code","execution_count":%,"metadata":{},"source":["value_% = %"],"outputs":[{"output_type":"stream","name":"stdout","text":["result of cell %\\n"]}]}""", index, index, index, index)
    }

    source += "]}"
    return source
}

// A match in the middle of a long notebook is counted while the reader keeps a window of its blocks,
// and opens where it is. Closing during a search leaves nothing behind.
#test
{
    let file = Testing.tempFilePath("scope-long-notebook-", ".ipynb")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, longNotebook(4_000))
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    searchNotebook(ref host, window, "of cell 2999")
    Swag.require(window.searchMatches.count == 1)
    discard markedMatch(window)

    searchNotebook(ref host, window, "value_")
    Swag.require(window.searchMatches.count == 4_000)
    window.findPrevious()
    completeNotebookSearch(ref host, window)
    Swag.require(window.searchIndex == 3_999)
    discard markedMatch(window)

    // The work a pattern may spend grows with the notebook.
    window.setSearchOption(ViewerCommands.RegularExpression)
    searchNotebook(ref host, window, "of cell [0-9]*7\\b")
    Swag.require(window.searchMatches.count == 400 and window.searchBox.isValid())
    window.setSearchOption(ViewerCommands.RegularExpression)

    window.searchBox.setText("result")
    window.openFile(scopeTestFixturePath("ipynb/field-notes.ipynb"))
    completeViewerWindowClassification(ref host, window)
    Threading.waitUntil("the shorter notebook to replace the long one", func|host = ref host, window|()->bool
    {
        Swag.drainWork()
        host.pump()
        host.fireTimers()
        return (assume cast(*Notebook.Panel, window.currentView)).document.cells.count != 4_000
    })

    let next = assume cast(*Notebook.Panel, window.currentView)
    Swag.require(next.document.cells.count < 10 and window.searchMatches.isEmpty())
}
