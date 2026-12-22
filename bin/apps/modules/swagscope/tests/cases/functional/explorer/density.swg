#global private

using Core, Gui

func createDensityExplorer(host: *Testing.HeadlessHost, names: [..] const string)->*Explorer
{
    let workspace = testWorkspace(host)
    let explorer  = Explorer.create(workspace.primary.documentPanel, workspace.primary)
    workspace.primary.explorer       = explorer
    workspace.primary.explorerActive = true
    for name, index in names
    {
        explorer.entries.add({name: name, path: name, size: 100 - index, attempted: true})
    }

    explorer.show()
    resizeCell(explorer, 900)
    return explorer
}

func resizeCell(explorer: *Explorer, width: f32)
{
    explorer.setPosition(Math.Rectangle{0, 0, width, 500})
    explorer.applyLayout()
}

// Auto follows the width of its cell, keeps what is chosen, and stays the reader's choice.
#test
{
    var host: Testing.HeadlessHost
    let explorer = createDensityExplorer(ref host, ["a.txt", "b.txt", "c.txt", "d.txt"])
    defer host.shutdown()
    explorer.setMode(.Auto)
    Swag.require(explorer.mode == .Details)
    explorer.list.setFocusedIndex(2)
    explorer.list.selectLine(1)
    explorer.list.selectLine(2)
    for width in [520, 400, 360]
    {
        resizeCell(explorer, cast(f32, width))
        Swag.require(explorer.mode == .Details)
    }

    resizeCell(explorer, 300)
    Swag.require(explorer.mode == .Names and explorer.modeChoice == .Auto)
    Swag.require(explorer.list.isLineSelected(1) and
                 explorer.list.isLineSelected(2) and
                 explorer.selectedEntries().count == 2)
    resizeCell(explorer, 900)
    Swag.require(explorer.mode == .Details and explorer.list.selectedLineCount() == 2)

    // A mode the reader chose holds at every width.
    explorer.setMode(.Large)
    resizeCell(explorer, 300)
    Swag.require(explorer.mode == .Large and explorer.modeChoice == .Large)
    explorer.setMode(.Auto)
    Swag.require(explorer.mode == .Names)
}

// A folder of pictures keeps tiles, smaller ones in a narrow cell.
#test
{
    var host: Testing.HeadlessHost
    let explorer = createDensityExplorer(ref host, ["a.png", "b.png", "c.jpg"])
    defer host.shutdown()
    explorer.listing.path = "Z:/Pictures"
    explorer.setMode(.Auto)
    Swag.require(explorer.mode == .Medium)
    resizeCell(explorer, 300)
    Swag.require(explorer.mode == .Small)
    resizeCell(explorer, 700)
    Swag.require(explorer.mode == .Medium)
}

// Columns leave by rank before the name is cut, and come back, with their widths, with the room.
#test
{
    func shows(explorer: *Explorer, column: ExplorerColumn)->bool => explorer.shownColumns.contains(cast(u32, column))
    func fits(explorer: *Explorer)->bool =>
        explorer.list.header.contentWidth() <= explorer.list.listView.paddedClientRect().width + 0.5

    var host: Testing.HeadlessHost
    let explorer = createDensityExplorer(ref host, ["a.txt", "b.txt"])
    defer host.shutdown()
    explorer.setMode(.Details)
    let header = explorer.list.header
    let mask   = explorer.columns.mask
    Swag.require(explorer.shownColumns.count == 5 and header.itemWidthAt(0) == 320)

    // The default name narrows first, and the columns then leave one after the other.
    resizeCell(explorer, 660)
    Swag.require(explorer.shownColumns.count == 5 and header.itemWidthAt(0) < 320 and fits(explorer))
    resizeCell(explorer, 560)
    Swag.require(not shows(explorer, .Type) and explorer.shownColumns.count == 4 and fits(explorer))
    Swag.require(header.itemWidthAt(0) >= Explorer.ComfortableNameWidth)
    resizeCell(explorer, 400)
    Swag.require(shows(explorer, .Modified) and explorer.shownColumns.count == 2 and fits(explorer))

    // The column of the order stays in place of a more useful one.
    explorer.sortBy(cast(u32, ExplorerColumn.Size), false)
    Swag.require(shows(explorer, .Size) and not shows(explorer, .Modified) and header.sortDirection == .Ascending)
    Swag.require(explorer.columns.mask == mask)
    resizeCell(explorer, 900)
    Swag.require(explorer.shownColumns.count == 5 and
                 header.itemWidthAt(0) == 320 and
                 header.itemWidthAt(3) == 140)

    // A width given to the name is kept whole.
    header.setItemWidth(0, 400)
    resizeCell(explorer, 560)
    Swag.require(header.itemWidthAt(0) == 400 and explorer.shownColumns.count == 2 and shows(explorer, .Size))
    resizeCell(explorer, 900)
    Swag.require(header.itemWidthAt(0) == 400 and explorer.shownColumns.count == 5)
}

// Letters typed over the listing go to the first name they start, in every mode, and open nothing.
#test
{
    var host: Testing.HeadlessHost
    let explorer = createDensityExplorer(ref host, ["alpha.txt", "Beta.md", "bravo.txt", "mail.txt", "map notes.txt", "Map.txt", "Été.txt"])
    defer host.shutdown()
    let window = explorer.window
    for mode in [ExplorerMode.Names, .Details, .Small, .Medium, .Large]
    {
        explorer.setMode(mode)
        explorer.focusContent()
        explorer.jump = {}
        host.keyPress(.M)
        host.sendRune(.M, 'm'_rune)
        Swag.require(explorer.selected == 3 and not explorer.filterOpen and explorer.shown.count == 7)
        explorer.jump = {}
        host.sendRune(.B, 'b'_rune)
        Swag.require(explorer.selected == 1)
    }

    // Letters close together make a word; a letter no name continues with changes nothing.
    explorer.jump = {}
    var now = 1_000_000_u64
    explorer.typeName('m'_rune, now)
    explorer.typeName('a'_rune, now + 300_000)
    explorer.typeName('p'_rune, now + 900_000)
    Swag.require(explorer.selected == 4 and explorer.jump.text == "map")
    explorer.typeName('z'_rune, now + 1_000_000)
    Swag.require(explorer.selected == 4 and explorer.jump.text == "map")
    explorer.typeName('.'_rune, now + 1_100_000)
    Swag.require(explorer.selected == 5)

    // A pause starts another word, and the same letter again steps through its names and back.
    now += 10_000_000
    explorer.typeName('b'_rune, now)
    Swag.require(explorer.selected == 1)
    explorer.typeName('b'_rune, now + 100_000)
    Swag.require(explorer.selected == 2)
    explorer.typeName('b'_rune, now + 200_000)
    Swag.require(explorer.selected == 1)
    explorer.typeName('é'_rune, now + 5_000_000)
    Swag.require(explorer.selected == 6)

    // Inside a word, a letter is not the shortcut it is on its own.
    explorer.jump = {}
    host.sendRune(.M, 'm'_rune)
    host.sendRune(.A, 'a'_rune)
    explorer.jump.typedAt += 3_600_000_000
    host.keyPress(.I)
    host.sendRune(.I, 'i'_rune)
    Swag.require(explorer.jump.text == "mai" and
                 explorer.selected == 3 and
                 not window.infoSheet.isLocallyVisible())
    explorer.jump = {}
    window.updateSearchAvailability()
    host.keyPress(.F, .Control)
    Swag.require(explorer.filterOpen and window.searchBox.hasFocus())

    var commands: Commands.Catalog
    expect window.registerViewCommands(ref commands)
    expect commands.run("scope.explorer", ViewerCommands.JumpToName, ["--name=map"])
    Swag.require(explorer.selected == 4)
    for arguments in ["--name=zebra", "--name="]
    {
        var failed = false
        catch commands.run("scope.explorer", ViewerCommands.JumpToName, [arguments]) { failed = true }
        Swag.require(failed and explorer.selected == 4)
    }
}
