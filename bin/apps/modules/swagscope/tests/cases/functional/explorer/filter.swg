#global private

using Core, Gui

func explorerShowsEntry(explorer: *Explorer, name: string)->bool
{
    for index in explorer.shown where explorer.entries[index].name == name
    {
        return true
    }

    return false
}

// Combined file-kind filters resolve each file once and keep folders navigable.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false, width: 960, height: 640)
    let explorer = unwrap window.explorer
    explorer.entries.add({name: "image.png", path: "image.png", attempted: true})
    explorer.entries.add({name: "movie.mp4", path: "movie.mp4", attempted: true})
    explorer.entries.add({name: "Documents", path: "Documents", directory: true, attempted: true})
    showBoard(ref host, window, "Projects", "Documents")

    explorer.setKindFilter(.Videos)
    Swag.require(explorer.shown.count == 2 and
                 explorerShowsEntry(explorer, "movie.mp4") and
                 explorerShowsEntry(explorer, "Documents") and
                 not explorerShowsEntry(explorer, "image.png"))
    explorer.setKindFilter(.Images)
    Swag.require(explorer.shown.count == 3 and
                 explorerShowsEntry(explorer, "movie.mp4") and
                 explorerShowsEntry(explorer, "image.png") and
                 explorerShowsEntry(explorer, "Documents"))
    explorer.setKindFilter(.Videos)
    Swag.require(explorer.shown.count == 2 and
                 explorerShowsEntry(explorer, "image.png") and
                 explorerShowsEntry(explorer, "Documents") and
                 not explorerShowsEntry(explorer, "movie.mp4"))
}

// The folder filter keeps its place through focus changes, resizing and the sheet once opened.
// Escape returns to the listing while the field and its query stay visible.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false, width: 960, height: 640)
    let explorer = unwrap window.explorer
    for name in ["Alpha.txt", "Beta.md", "Alpine.png"]
    {
        explorer.entries.add({name: name, attempted: true})
    }

    showBoard(ref host, window, "Documents", "Notes")

    Swag.require(not window.searchGroup.isVisible() and explorer.searchButton.isVisible())
    host.keyPress(.F, .Control)
    Swag.require(window.searchBox.hasFocus())
    Swag.require(not window.searchBar.isLocallyVisible() and window.searchGroup.isVisible())
    let bar   = window.searchGroup.surfaceRect()
    let tools = explorer.tools.surfaceRect()
    Swag.require(bar.right() < tools.x)
    window.searchBox.setText("Alpha")
    Swag.require(explorer.shown.count == 1)
    window.toggleInformation()
    Swag.require(window.infoSheet.docked and explorer.tools.surfaceRect().y == tools.y)
    Swag.require(window.searchGroup.surfaceRect().right() < explorer.tools.surfaceRect().x)
    Swag.require(explorer.tools.surfaceRect().right() <= window.infoSheet.surfaceRect().x)
    host.keyPress(.Escape)
    Swag.require(window.isExploring() and not window.searchShown)
    Swag.require(window.searchGroup.isVisible())
    Swag.require(window.infoSheet.isLocallyVisible())
    Swag.require(explorer.filter.text() == "Alpha" and explorer.shown.count == 1)
    Swag.require(explorer.grid.hasFocus())

    host.keyPress(.F, .Control)
    Swag.require(window.searchBox.hasFocus())
    window.searchBox.setText("Beta")
    host.keyPress(.Return)
    Swag.require(explorer.shown.count == 1)
    host.keyPress(.Escape)
    Swag.require(explorer.filter.text() == "Beta" and explorer.shown.count == 1)
    Swag.require(window.infoSheet.isLocallyVisible() and explorer.grid.hasFocus())
    window.searchBox.setText("")
    Swag.require(not explorer.filter.text().count and explorer.shown.count == 3)

    host.keyPress(.L, .Control)
    Swag.require(explorer.address.edit.hasFocus())
    host.keyPress(.Escape)
    Swag.require(window.isExploring() and not explorer.address.edit.isLocallyVisible())

    window.setFullScreen(true)
    host.keyPress(.Escape)
    Swag.require(window.fullScreen and not window.infoSheet.isLocallyVisible())
    host.keyPress(.Escape)
    Swag.require(window.isExploring() and not window.fullScreen)
    host.keyPress(.Escape)
    Swag.require(window.isExploring())
}

// The folder filter uses the same case, word and expression rules as document search.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false, width: 960, height: 640)
    let explorer = unwrap window.explorer
    for name in ["Alpha.txt", "alpha.md", "Alphabet.png", "Beta.txt"]
    {
        explorer.entries.add({name: name, attempted: true})
    }

    showBoard(ref host, window, "Documents", "Notes")
    Swag.require(not window.searchOptionsButton.isVisible())
    window.sendCommandEvent(ViewerCommands.Find)
    Swag.require(window.searchOptionsButton.isLocallyVisible())
    let menu = window.createSearchOptionsMenu()
    Swag.require(menu.items.count == 6)     // The scope, a separator, then the three match rules.
    menu.destroy()

    window.searchBox.setText("alpha")
    Swag.require(explorer.shown.count == 3)
    window.setSearchOption(ViewerCommands.MatchCase)
    Swag.require(explorer.shown.count == 1)
    window.setSearchOption(ViewerCommands.MatchCase)
    window.setSearchOption(ViewerCommands.WholeWord)
    Swag.require(explorer.shown.count == 2)
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("^Alpha.*\\.txt$")
    Swag.require(explorer.shown.count == 1)
    window.searchBox.setText("(")
    Swag.require(not window.searchBox.isValid() and explorer.shown.isEmpty())
}

// Resizing keeps the opened filter and listing tools on one line.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, true, films: false, scale: 1.5, width: 960, height: 640)
    let explorer = unwrap window.explorer
    showBoard(ref host, window, "Documents", "Notes")
    explorer.revealFilter()
    window.resize(ViewerWindow.MinWidth, 640)

    window.applyLayout()

    let bar   = window.searchGroup.surfaceRect()
    let tools = explorer.tools.surfaceRect()
    Swag.require(bar.right() < tools.x)
    Swag.require(Math.abs(bar.vertCenter() - tools.vertCenter()) < 1)
    Swag.require(window.searchBox.hasFocus())
}

// The search glyph opens the field in place, and a query leaves a chip once the field is put away.
// The glyph, Escape on an empty field, the slash key and typing in the cell are the routes.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false, width: 960, height: 640)
    let explorer = unwrap window.explorer
    for name in ["Alpha.txt", "Beta.md", "Alpine.png"]
    {
        explorer.entries.add({name: name, attempted: true})
    }

    showBoard(ref host, window, "Documents", "Notes")
    Swag.require(not window.searchGroup.isVisible() and
                 not explorer.queryChip.isLocallyVisible() and
                 not explorer.kindChip.isLocallyVisible())

    host.clickWnd(explorer.searchButton)
    Swag.require(explorer.filterOpen and window.searchGroup.isVisible() and window.searchBox.hasFocus())
    Swag.require(window.searchOptionsButton.isLocallyVisible())
    host.keyPress(.Escape)
    Swag.require(not explorer.filterOpen and not window.searchGroup.isVisible() and explorer.grid.hasFocus())

    explorer.grid.setFocus()
    host.keyPress(.Oem2)
    Swag.require(explorer.filterOpen and window.searchBox.hasFocus())
    host.keyPress(.Escape)
    Swag.require(not explorer.filterOpen)

    explorer.grid.setFocus()
    host.keyPress(.A)
    host.sendRune(.A, 'a'_rune)
    Swag.require(explorer.filterOpen and window.searchBox.hasFocus() and window.searchBox.text() == "a")
    window.searchBox.setText("Alp")
    Swag.require(explorer.shown.count == 2)
    Swag.require(not explorer.queryChip.isLocallyVisible())

    host.clickWnd(explorer.searchButton)
    Swag.require(not explorer.filterOpen and not window.searchGroup.isVisible())
    Swag.require(explorer.queryChip.isLocallyVisible() and explorer.queryChip.text.toString() == "Alp")
    Swag.require(explorer.address.surfaceRect().right() <= explorer.queryChip.surfaceRect().x)
    Swag.require(explorer.queryChip.surfaceRect().right() <= explorer.tools.surfaceRect().x)

    host.clickWnd(explorer.queryChip)
    Swag.require(window.searchBox.text().count == 0 and explorer.shown.count == 3)
    Swag.require(not explorer.queryChip.isLocallyVisible() and not explorer.filterOpen)
}

// Ctrl 1 to 5 choose the way the listing is shown, in the order of the View menu.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false, width: 960, height: 640)
    let explorer = unwrap window.explorer
    for name in ["Alpha.txt", "Beta.md"]
    {
        explorer.entries.add({name: name, attempted: true})
    }

    showBoard(ref host, window, "Documents", "Notes")
    host.keyPress(.D2, .Control)
    Swag.require(explorer.mode == .Details)
    host.keyPress(.D4, .Control)
    Swag.require(explorer.mode == .Medium)
    host.keyPress(.D1, .Control)
    Swag.require(explorer.mode == .Names)
}

// Taking one criterion out of a query leaves the others as they were written.
#test
{
    let cases: [7] {query, removed, rest: string} = [
        {"alpha ext:md size:>2KB", "ext:md",    "alpha size:>2KB"},
        {"alpha ext:md size:>2KB", "alpha",     "ext:md size:>2KB"},
        {"ext:md two words",       "two words", "ext:md"},
        {"two words",              "two words", ""},
        {"SIZE:oops alpha",        "SIZE:oops", "alpha"},
        {"ext:md ext:md",          "ext:md",    "ext:md"},
        {"alpha ext:md",           "beta",      "alpha ext:md"}]
    for example in cases
    {
        Swag.require(explorerQueryWithout(example.query, example.removed) == example.rest, example.query)
    }
}

// Each criterion of the query stands on its own chip, and lifting one keeps the others.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false, width: 1_200, height: 640)
    let explorer = unwrap window.explorer
    explorer.entries.add({name: "alpha.md", size: 4_096, attempted: true})
    explorer.entries.add({name: "alpha.txt", size: 4_096, attempted: true})
    explorer.entries.add({name: "beta.md", size: 4_096, attempted: true})
    explorer.entries.add({name: "alpine.md", size: 16, attempted: true})
    showBoard(ref host, window, "Documents", "Notes")
    explorer.filter.setText("alp ext:md size:>1KB")
    Swag.require(explorer.shown.count == 1 and explorer.factChips.count == 2)
    Swag.require(explorer.queryChip.text == "alp" and
                 explorer.factChips[0].text == "ext:md" and
                 explorer.factChips[1].text == "size:>1KB")
    Swag.require(explorer.queryChip.surfaceRect().right() <= explorer.factChips[0].surfaceRect().x)
    Swag.require(explorer.factChips[0].surfaceRect().right() <= explorer.factChips[1].surfaceRect().x)

    host.clickWnd(explorer.factChips[0])
    Swag.require(explorer.filter.text() == "alp size:>1KB" and explorer.shown.count == 2)
    Swag.require(explorer.factChips[0].text == "size:>1KB" and not explorer.factChips[1].isLocallyVisible())

    host.clickWnd(explorer.queryChip)
    Swag.require(explorer.filter.text() == "size:>1KB" and explorer.shown.count == 3)
    Swag.require(not explorer.queryChip.isLocallyVisible() and explorer.factChips[0].isLocallyVisible())

    // A query that leaves nothing gives its rows back when the criterion in the way is lifted.
    explorer.filter.setText("alp ext:md size:>1GB")
    Swag.require(explorer.shown.isEmpty() and explorer.emptyClear.isLocallyVisible())
    Swag.require(window.runWindowCommand(ViewerCommands.RemoveCriterion, ["--criterion=ext:md"]))
    Swag.require(explorer.filter.text() == "alp size:>1GB" and explorer.shown.isEmpty())
    Swag.require(window.runWindowCommand(ViewerCommands.RemoveCriterion, []))
    Swag.require(explorer.filter.text() == "alp" and
                 explorer.shown.count == 3 and
                 not explorer.emptyClear.isLocallyVisible())
    Swag.require(not window.runWindowCommand(ViewerCommands.RemoveCriterion, ["--criterion=ext:md"]))
    host.clickWnd(explorer.queryChip)
    Swag.require(explorer.filter.text().count == 0 and explorer.shown.count == 4)
    Swag.require(window.isExploring() and window.currentFile.isEmpty())
}

// The listing worker reads what every name says of its file, and the page asks nothing more of the
// names: each key of a filter goes through every row of the folder.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(Path.combine(root, "holiday.mp4"), "film")
    discard expect File.writeAllText(Path.combine(root, "holiday.png"), "picture")
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    for ref entry in explorer.entries
    {
        Swag.require(entry.nameFacts.read != entry.directory)
        if entry.name == "holiday.mp4"
        {
            Swag.require(entry.nameFacts.icon == .FileVideo and entry.nameFacts.media)
            Swag.require(window.index.plugins[entry.nameFacts.plugin].key == "video")
            entry.nameFacts.icon = .FileImage
        }
    }

    // The three folders stay navigable; the film read above as a picture stands with the pictures.
    explorer.setKindFilter(.Images)
    Swag.require(explorer.shown.count == 5)
    explorer.setKindFilter(.All)
    explorer.setKindFilter(.Videos)
    Swag.require(explorer.shown.count == 3)
}
