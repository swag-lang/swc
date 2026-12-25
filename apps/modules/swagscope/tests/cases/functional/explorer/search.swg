#global private

using Core, Gui

// Creates a folder tree holding "alpha" at several depths, beside names that do not match, and
// returns its root.
internal func searchFixture()->String
{
    let root = Testing.tempFilePath("scope-search-", "")
    for folder in ["notes/deep", "src", "alphabet", ".cache"]
    {
        expect Directory.create(Path.combine(root, folder), recurse: true)
    }

    for name in ["alpha.txt", "readme.txt", "notes/alpha.md", "notes/deep/alpha-long.txt", "notes/plan.md",
                 "src/ALPHA.c", "alphabet/zebra.txt", ".cache/alpha.bin"]
    {
        discard expect File.writeAllText(Path.combine(root, name), name)
    }

    discard expect File.writeAllText(Path.combine(root, ".alpharc"), "hidden")
    return root
}

internal func openSearchFolder(host: *Testing.HeadlessHost, root: string)->*ViewerWindow
{
    host.setup(960, 560)
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    window.openExplorer(root)
    completeExplorer(host, unwrap window.explorer)
    return window
}

internal func completeSearch(host: *Testing.HeadlessHost, explorer: *Explorer)
{
    Threading.waitUntil("the search to end", func|host, explorer|()->bool
    {
        if explorer.search.running
        {
            explorer.search.traversal.task.wait()
            host.pump()
        }

        return not explorer.search.running
    })
}

func menuItem(menu: *MenuCtrl, id: string)->maybe *PopupMenuItem
{
    for item in menu.items where item!.id == id
    {
        return item
    }

    return null
}

// Lists what the page shows, each row as its path from the folder.
func shownResults(explorer: *Explorer)->String
{
    var result: String
    for index in explorer.shown
    {
        let entry = ref explorer.entries[index]
        if result.count
        {
            result += " "
        }

        if not entry.location.isEmpty()
        {
            result += entry.location
            result += "/"
        }

        result += entry.name
    }

    return result
}

// A query filters the folder until it is asked to look below it. The results name their folders,
// leave hidden items out, and give way to the folder as it stood once the query is lifted.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    for index in 60
    {
        discard expect File.writeAllText(Path.combine(root, Format.toString("row-%{02}.txt", index)), "row")
    }

    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    let rows = explorer.shown.count
    explorer.revealRow(40)
    let chosen = explorer.entries[explorer.selected].path
    let scroll = explorer.list.scrollWnd.scrollPosition().y
    Swag.require(scroll > 0)

    window.sendCommandEvent(ViewerCommands.Find)
    window.searchBox.setText("alpha")
    Swag.require(shownResults(explorer) == "alphabet alpha.txt", shownResults(explorer).toString())
    Swag.require(not explorer.scopeChip.isLocallyVisible())

    window.sendCommandEvent(ViewerCommands.SearchBelow)
    Swag.require(explorer.search.active and explorer.search.running)
    Swag.require(explorer.stopLink.isLocallyVisible())
    completeSearch(ref host, explorer)
    Swag.require(shownResults(explorer) == "alphabet notes/deep/alpha-long.txt src/ALPHA.c notes/alpha.md alpha.txt", shownResults(explorer).toString())
    Swag.require(explorer.mode == .Details and explorer.shownColumns[1] == cast(u32, ExplorerColumn.Location))
    Swag.require(explorer.scopeChip.isLocallyVisible() and not explorer.stopLink.isLocallyVisible())
    Swag.require(explorer.footLabel.text() == Format.toString(appStrings().explore_Matches, 5))

    // The folder that was not entered is counted beside the results.
    Swag.require(explorer.skippedLink.isLocallyVisible() and explorer.search.skipped.count == 1)
    Swag.require(explorer.search.skipped[0].reason == .Hidden)

    explorer.sortBy(cast(u32, ExplorerColumn.Location), false)
    Swag.require(shownResults(explorer) == "alphabet alpha.txt notes/alpha.md notes/deep/alpha-long.txt src/ALPHA.c", shownResults(explorer).toString())

    window.searchBox.setText("")
    Swag.require(not explorer.search.active and explorer.sortColumn == 0)
    Swag.require(explorer.shown.count == rows and not explorer.shownColumns.contains(cast(u32, ExplorerColumn.Location)))
    Swag.require(explorer.selected < explorer.entries.count and explorer.entries[explorer.selected].path == chosen)
    Swag.require(explorer.list.scrollWnd.scrollPosition().y == scroll)
}

// File facts compose with the scope and leave folders out; a pattern reads each name.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()

    explorer.setSearchBelow(true, "alpha ext:txt")
    completeSearch(ref host, explorer)
    Swag.require(shownResults(explorer) == "notes/deep/alpha-long.txt alpha.txt", shownResults(explorer).toString())

    // A new question replaces the one still being answered.
    explorer.setSearchBelow(true, "zebra")
    explorer.setSearchBelow(true, "plan")
    completeSearch(ref host, explorer)
    Swag.require(shownResults(explorer) == "notes/plan.md", shownResults(explorer).toString())

    window.sendCommandEvent(ViewerCommands.RegularExpression)
    explorer.setSearchBelow(true, "^alpha.*(md|c)$")
    completeSearch(ref host, explorer)
    Swag.require(shownResults(explorer) == "src/ALPHA.c notes/alpha.md", shownResults(explorer).toString())
    window.sendCommandEvent(ViewerCommands.MatchCase)
    completeSearch(ref host, explorer)
    Swag.require(shownResults(explorer) == "notes/alpha.md", shownResults(explorer).toString())

    explorer.setSearchBelow(true, "(")
    completeSearch(ref host, explorer)
    Swag.require(explorer.shown.isEmpty() and explorer.footLabel.text() == appStrings().ui_SearchInvalidRegularExpression)
}

// Kinds of file sift the results without another traversal, and only keep folders when asked.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    explorer.setSearchBelow(true, "alpha")
    completeSearch(ref host, explorer)
    explorer.setKindFilter(.Documents)
    Swag.require(not explorer.search.running)
    Swag.require(shownResults(explorer) == "notes/deep/alpha-long.txt src/ALPHA.c notes/alpha.md alpha.txt", shownResults(explorer).toString())
    explorer.setKindFilter(.All)
    explorer.setKindFilter(.Folders)
    Swag.require(shownResults(explorer) == "alphabet", shownResults(explorer).toString())
}

// Stopping keeps the rows already found and says the answer is partial. The end of the worker
// then leaves the page alone.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    explorer.setSearchBelow(true, "alpha")
    window.sendCommandEvent(ViewerCommands.StopSearch)
    Swag.require(explorer.search.active and explorer.search.stopped and not explorer.search.running)
    let kept = explorer.entries.count
    explorer.search.traversal.task.wait()
    host.pump()
    Swag.require(explorer.entries.count == kept and explorer.search.stopped)
    Swag.require(Utf8.startsWith(explorer.footLabel.text(), appStrings().explore_SearchStopped))

    // Refreshing asks the question again, and answers it in full.
    explorer.forceRefresh()
    completeExplorer(ref host, explorer)
    completeSearch(ref host, explorer)
    Swag.require(explorer.shown.count == 5 and not explorer.search.stopped)
}

// Opening a folder among the results leaves the query behind; Back asks it again and returns to
// the row, and the folder still opens where it was left before the search.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    explorer.revealPath(Path.combine(root, "readme.txt"))
    explorer.setSearchBelow(true, "alpha")
    completeSearch(ref host, explorer)
    explorer.revealRow(0)
    explorer.activate(explorer.selected)
    completeExplorer(ref host, explorer)
    Swag.require(Path.equals(explorer.listing.path, Path.combine(root, "alphabet")))
    Swag.require(explorer.filter.text().count == 0 and not explorer.search.below)
    Swag.require(shownResults(explorer) == "zebra.txt" and not explorer.search.active)

    explorer.goBack()
    completeExplorer(ref host, explorer)
    completeSearch(ref host, explorer)
    Swag.require(explorer.search.active and explorer.shown.count == 5)
    Swag.require(explorer.entries[explorer.selected].name == "alphabet")

    explorer.scopeChip.sigCleared.call(explorer.scopeChip)
    Swag.require(not explorer.search.active and explorer.filter.text() == "alpha" and explorer.shown.count == 2)
    explorer.clearQuery()
    Swag.require(explorer.shown.count == 5)
}

// Files of several folders are stepped through in the order of the results, and closing the
// reader returns to them.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    explorer.setSearchBelow(true, "alpha")
    completeSearch(ref host, explorer)
    let first  = Path.combine(root, "notes/deep/alpha-long.txt")
    let second = Path.combine(root, "src/ALPHA.c")
    explorer.revealPath(first)
    explorer.activate(explorer.selected)
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(window.currentFile, first) and window.fileSequence().files.count == 4)
    window.navigate(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(window.currentFile, second))
    window.closeFile()

    // The reader leaves once its own background work has ended.
    Threading.waitUntil("the reader to leave", func|host = ref host, window|()->bool
    {
        if window.isExploring()
        {
            return true
        }

        host.pump()
        if window.startupTimer
        {
            host.fireTimer(window.startupTimer)
        }

        return window.isExploring()
    })

    Swag.require(window.isExploring() and explorer.search.active and explorer.shown.count == 5)
    Swag.require(Path.equals(explorer.entries[explorer.selected].path, second))
    Swag.require(explorer.filter.text() == "alpha" and not explorer.search.running)
}

// A result can be shown among its neighbours, chosen in the folder that holds it.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    explorer.setSearchBelow(true, "alpha")
    completeSearch(ref host, explorer)
    let result = Path.combine(root, "notes/alpha.md")
    let menu   = window.createFileActionsMenu(result)
    Swag.require(menuItem(menu, ViewerCommands.ShowInItsFolder) != null)
    menu.destroy()

    explorer.revealPath(result)
    window.sendCommandEvent(ViewerCommands.ShowInItsFolder)
    completeExplorer(ref host, explorer)
    Swag.require(Path.equals(explorer.listing.path, Path.combine(root, "notes")))
    Swag.require(explorer.shown.count == 3 and explorer.entries[explorer.selected].name == "alpha.md")
}

// The traversal is bounded, and a folder it cannot read is recorded rather than failing it.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var found:     Array!{ExplorerEntry}
    var skipped:   Array!{ExplorerSkippedPlace}
    var traversal: ExplorerTraversal
    var host:      Testing.HeadlessHost
    host.setup(320, 200)
    defer host.shutdown()
    traversal.root       = root
    traversal.query      = "alpha"
    traversal.maxMatches = 2
    traversal.start()
    traversal.wait()
    var progress = traversal.take(ref found, ref skipped)
    Swag.require(progress.limited and progress.matches == 2 and found.count == 2)

    traversal.root = Path.combine(root, "missing")
    traversal.start()
    traversal.wait()
    progress = traversal.take(ref found, ref skipped)
    Swag.require(not progress.limited and found.isEmpty() and progress.skipped == 1)
    Swag.require(skipped[0].reason == .Unreadable and skipped[0].path == traversal.root)
}

// A tool starts a search by name, reads how far it went and which places it left out.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    Swag.require(window.runWindowCommand(ViewerCommands.SearchBelow, ["query: alpha ext:md"]))
    completeSearch(ref host, explorer)
    Swag.require(shownResults(explorer) == "notes/alpha.md", shownResults(explorer).toString())

    var commands: Commands.Catalog
    expect window.registerViewCommands(ref commands)
    var reading: ExplorerSearchReading
    expect commands.run("scope.explorer", ViewerCommands.SearchRead, [], receive: func|result = ref reading|(value) fail { deref result = try cast(ExplorerSearchReading, value) })
    Swag.require(reading.active and reading.query == "alpha ext:md" and reading.matches == 1)
    Swag.require(reading.skipped == 1 and Utf8.contains(reading.places[0], ".cache"))

    let sheet = OptionSheet.View.create(explorer.skippedLink, func|explorer|(page) { explorer.describeSkippedPlaces(page) }, owner: explorer)
    defer sheet.destroy()
    sheet.refresh()
    Swag.require(sheet.activateRow(".cache"))
}

// The match options carry the scope beside them, and the choice in force is the marked one.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let window = openSearchFolder(ref host, root)
    defer host.shutdown()
    let menu = window.createSearchOptionsMenu()
    defer menu.destroy()
    Swag.require(menuItem(menu, ViewerCommands.SearchFolder)!.checked)
    Swag.require(not menuItem(menu, ViewerCommands.SearchBelow)!.checked)
}
