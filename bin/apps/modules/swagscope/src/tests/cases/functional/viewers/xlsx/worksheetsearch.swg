#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Viewers

func completeWorksheetFind(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    for 64 where window.searchTimer
    {
        host.fireTimer(window.searchTimer)
    }

    Swag.require(window.searchTimer == null)
}

// Find moves through the formatted cells of the workbook and keeps the search box focused.
#test
{
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("xlsx/sample.xlsx"), false)
    let view   = assume cast(*Xlsx.Panel, window.currentView)
    Swag.require(window.searchBox.isEnabled())

    window.showSearch()
    window.searchBox.setText("t")
    completeWorksheetFind(ref host, window)
    Swag.require(window.searchMatches.count == 2 and window.searchCountLabel.text() == "1/2")
    Swag.require(view.sheet == 0 and view.grid!.selected.label() == "C1")
    Swag.require(view.grid!.selectedText() == "TRUE")
    Swag.require(window.searchBox.hasFocus())

    window.findNext()
    Swag.require(view.sheet == 1 and view.grid.selected.label() == "A1")
    Swag.require(view.grid.selectedText() == "Second sheet")
    Swag.require(window.searchCountLabel.text() == "2/2" and window.searchBox.hasFocus())
    window.findNext()
    Swag.require(view.sheet == 0 and view.grid.selectedText() == "TRUE")
    window.findPrevious()
    Swag.require(view.sheet == 1 and view.grid.selectedText() == "Second sheet")
}

// A hidden sheet is searchable only after the reader reveals it.
#test
{
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("xlsx/navigation.xlsx"), false)
    let view   = assume cast(*Xlsx.Panel, window.currentView)
    window.showSearch()
    window.searchBox.setText("Intermediate result")
    completeWorksheetFind(ref host, window)
    Swag.require(window.searchMatches.isEmpty() and view.sheet == 2)

    view.setShowHidden(true)
    window.searchBox.setText("Intermediate")
    completeWorksheetFind(ref host, window)
    Swag.require(window.searchMatches.count == 1 and view.sheet == 1)
    Swag.require(view.grid!.selectedText() == "Intermediate result")
}

// Exact-cap result counts have no overflow mark until at least one match has been discarded.
#[Swag.TestTag("stress")]
#test
{
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("xlsx/sample.xlsx"), false)
    window.instances[window.activeChoiceIndex].collectMatches = func(query, _, _, matches)->bool
    {
        matches.resize(query == "exact" ? 100_000 : 100_001)
        return true
    }

    window.showSearch()
    window.searchBox.setText("exact")
    completeWorksheetFind(ref host, window)
    Swag.require(window.searchMatches.count == 100_000 and not window.searchMatchesCapped)
    window.searchBox.setText("overflow")
    completeWorksheetFind(ref host, window)
    Swag.require(window.searchMatches.count == 100_000 and window.searchMatchesCapped)
}
