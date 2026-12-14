#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui

// Returns a window holding an explorer on `names`, each file weighing `size` bytes more than the
// one before, laid out at its settled size.
func headerExplorer(host: *Testing.HeadlessHost, names: [..] const string, width = 960)->*ViewerWindow
{
    host.setup(width, 600)
    shipFrame(host)
    registerAppStrings(ref host.app.resources)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    window.applyLayout()
    for name, index in names
    {
        explorer.entries.add({name: name, path: name, size: 1000 * (index + 1), attempted: true})
    }

    explorer.fill()
    window.applyLayout()
    return window
}

// The View button uses the mode glyph without a caption, whatever the mode.
#test
{
    var host: Testing.HeadlessHost
    let window   = headerExplorer(ref host, ["a.txt", "b.txt"])
    let explorer = unwrap window.explorer
    let modes    = [ExplorerMode.Names, .Details, .Small, .Medium, .Large]
    for mode in modes
    {
        explorer.setMode(mode)
        window.applyLayout()
        Swag.require(explorer.modeMenu.isVisible() and explorer.modeMenu.text().count == 0)
        Swag.require(explorer.modeMenu.icon == window.explorerModeIcon(mode))
    }

    // The button opens the options of the page: view, order, kinds and search stand on it.
    let text = appStrings()
    for row in [text.explore_View, text.explore_Sort, text.explore_FilterByType, text.ui_SearchOptions]
    {
        let sheet = OptionSheet.View.create(explorer.modeMenu, func|explorer|(page) { explorer.describeViewOptions(page) }, owner: explorer)
        sheet.refresh()
        Swag.require(sheet.activateRow(row))
        sheet.destroy()
    }
}

// The header controls stay within the Explorer pane as it narrows, with or without a filter.
#test
{
    for width in [200, 280, 380, 640, 960]
    {
        var host: Testing.HeadlessHost
        let window   = headerExplorer(ref host, ["alpha.txt", "beta.txt"], width)
        let explorer = unwrap window.explorer
        explorer.setMode(.Medium)
        window.applyLayout()

        let header = explorer.header.surfaceRect()
        Swag.require(explorer.modeMenu.text().count == 0)
        Swag.require(header.contains(explorer.modeMenu.surfaceRect()) and header.contains(explorer.searchButton.surfaceRect()))
        Swag.require(header.contains(explorer.tools.surfaceRect()))
        Swag.require(explorer.address.surfaceRect().right() <= explorer.tools.surfaceRect().x)
        if explorer.sortButton.isVisible()
        {
            Swag.require(header.contains(explorer.sortButton.surfaceRect()) and explorer.sortButton.text().count != 0)
        }

        explorer.filterOpen = true
        explorer.layoutTools()
        window.applyLayout()
        let field = window.searchBox.surfaceRect()
        Swag.require(field.x >= header.x and field.right() <= header.right(),
                     Format.toString("width=%; header=% to %; field=% to %", width, header.x, header.right(), field.x, field.right()))
        if explorer.modeMenu.isVisible()
        {
            let mode = explorer.modeMenu.surfaceRect()
            Swag.require(field.right() <= mode.x or mode.right() <= field.x,
                         Format.toString("width=%; field=%..%; mode=%..%", width,
                                         field.x, field.right(), mode.x, mode.right()))
        }
        if window.searchOptionsButton.isLocallyVisible()
        {
            Swag.require(header.contains(window.searchOptionsButton.surfaceRect()))
        }
    }
}

// The foot counts the listing, the choice and the filter; a filter also stands as a chip.
#test
{
    var host: Testing.HeadlessHost
    let window   = headerExplorer(ref host, ["alpha.txt", "beta.txt", "alpine.md", "gamma.md"])
    let explorer = unwrap window.explorer
    let text     = appStrings()
    Swag.require(explorer.foot.isLocallyVisible() and explorer.foot.surfaceRect().bottom() <= window.documentPanel.surfaceRect().bottom())
    Swag.require(explorer.footLabel.text() == explorer.status.text())
    Swag.require(Utf8.startsWith(explorer.footLabel.text(), Format.toString(text.explore_Count, 4)))
    Swag.require(not explorer.openLink.isLocallyVisible() and not explorer.compareLink.isLocallyVisible())

    // A choice adds its count and weight to the count of the folder.
    explorer.selectedFiles.add(0)
    explorer.selectedFiles.add(1)
    explorer.selected = 1
    explorer.showMediaInfo()
    let chosen = Format.toString(text.explore_SelectedSize, 2, StrConv.toDisplaySize(3000))
    Swag.require(explorer.footLabel.text() == Format.toString("% · %", explorer.footCount, chosen).toString())

    // A filter says how many items pass, and the chips name the filters in force.
    explorer.selectedFiles.clear()
    explorer.selected = Swag.U64.Max
    explorer.filter.setText("al")
    Swag.require(explorer.shown.count == 2)
    Swag.require(Utf8.startsWith(explorer.footLabel.text(), Format.toString(text.explore_OfItems, 2, 4)))
    Swag.require(explorer.queryChip.isLocallyVisible() and explorer.queryChip.text.toString() == "al")
    explorer.setKindFilter(.Documents)
    Swag.require(explorer.kindChip.isLocallyVisible() and explorer.kindChip.text.toString() == text.explore_FilterDocuments)
    Swag.require(explorer.kindChip.surfaceRect().right() <= explorer.queryChip.surfaceRect().x)
    explorer.setKindFilter(.All)
    explorer.filter.setText("")
    Swag.require(not explorer.queryChip.isLocallyVisible() and not explorer.kindChip.isLocallyVisible())
    Swag.require(Utf8.startsWith(explorer.footLabel.text(), Format.toString(text.explore_Count, 4)))
}

// Chips and tools keep their place in a narrow cell: the path gives way, never the controls.
#test
{
    var host: Testing.HeadlessHost
    let window   = headerExplorer(ref host, ["alpha.txt", "beta.txt"], width: 380)
    let explorer = unwrap window.explorer
    explorer.setMode(.Large)
    explorer.filter.setText("al")
    explorer.setKindFilter(.Documents)
    window.applyLayout()
    let header = explorer.header.surfaceRect()
    Swag.require(header.height == Explorer.HeaderHeight)
    Swag.require(explorer.backButton.isVisible() and
                 explorer.forwardButton.isVisible() and
                 explorer.upButton.isVisible())
    Swag.require(explorer.modeMenu.isVisible() and explorer.searchButton.isVisible())
    Swag.require(header.contains(explorer.searchButton.surfaceRect()) and header.contains(explorer.modeMenu.surfaceRect()))
    Swag.require(explorer.upButton.surfaceRect().right() <= explorer.address.surfaceRect().x)
    Swag.require(explorer.address.surfaceRect().right() <= explorer.tools.surfaceRect().x)
    if explorer.queryChip.isLocallyVisible()
    {
        Swag.require(explorer.queryChip.surfaceRect().right() <= explorer.tools.surfaceRect().x)
    }
}

// Each cell navigates its own history through its own buttons.
#test
{
    let root = Testing.tempFilePath("scope-cell-nav-", "")
    expect Directory.create(Path.combine(root, "left/inner"), recurse: true)
    expect Directory.create(Path.combine(root, "right/inner"), recurse: true)
    defer discard catch Directory.delete(root, recurse: true)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let file = scopeTestFixturePath("cpp/sample.cpp")
    workspace.openScene([file, scopeTestFixturePath("png/sample.png")], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let left  = unwrap scene.views[0].document
    let right = unwrap scene.views[1].document
    left.openExplorer(Path.combine(root, "left"))
    right.openExplorer(Path.combine(root, "right"))
    let first  = unwrap left.explorer
    let second = unwrap right.explorer
    completeExplorer(ref host, first)
    completeExplorer(ref host, second)
    Swag.require(not first.backButton.isEnabled() and not second.backButton.isEnabled())
    Swag.require(first.upButton.isEnabled() and second.upButton.isEnabled())

    // Entering a folder in one cell enables only that cell's Back.
    first.navigate(Path.combine(root, "left/inner"))
    completeExplorer(ref host, first)
    Swag.require(first.backButton.isEnabled() and not second.backButton.isEnabled())
    Swag.require(Path.equals(second.listing.path, Path.combine(root, "right")))

    // The Back button of the cell takes that cell back and leaves the other where it is.
    host.clickWnd(first.backButton)
    completeExplorer(ref host, first)
    Swag.require(Path.equals(first.listing.path, Path.combine(root, "left")))
    Swag.require(first.forwardButton.isEnabled() and not second.forwardButton.isEnabled())
    Swag.require(Path.equals(second.listing.path, Path.combine(root, "right")))

    host.clickWnd(first.forwardButton)
    completeExplorer(ref host, first)
    Swag.require(Path.equals(first.listing.path, Path.combine(root, "left/inner")))

    // Parent Folder acts on the cell holding the button.
    host.clickWnd(second.upButton)
    completeExplorer(ref host, second)
    Swag.require(Path.equals(second.listing.path, root))
    Swag.require(Path.equals(first.listing.path, Path.combine(root, "left/inner")))
}

// With several files chosen the foot offers to open or compare them.
#test
{
    let root = Testing.tempFilePath("scope-foot-links-", "")
    expect Directory.create(root, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    for name in ["one.txt", "two.txt", "three.txt"]
    {
        expect File.writeAllText(Path.combine(root, name), name)
    }

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("png/sample.png")], .SideBySide)
    openViews(ref host, workspace)
    let document = workspace.activeDocument()
    document.openExplorer(root)
    let explorer = unwrap document.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Medium)
    document.applyLayout()
    Swag.require(explorer.shown.count == 3)
    Swag.require(not explorer.openLink.isLocallyVisible() and not explorer.compareLink.isLocallyVisible())

    explorer.selectedFiles.add(explorer.shown[0])
    explorer.selectedFiles.add(explorer.shown[1])
    explorer.selected = explorer.shown[1]
    explorer.showMediaInfo()
    Swag.require(explorer.openLink.isLocallyVisible() and explorer.compareLink.isLocallyVisible())
    Swag.require(explorer.openLink.text() == appStrings().cmd_OpenChosen and explorer.compareLink.text() == appStrings().scene_Compare)
    let foot = explorer.foot.surfaceRect()
    Swag.require(foot.contains(explorer.openLink.surfaceRect()) and foot.contains(explorer.compareLink.surfaceRect()))
    Swag.require(explorer.openLink.surfaceRect().right() <= explorer.compareLink.surfaceRect().x)
    Swag.require(explorer.footLabel.surfaceRect().right() <= explorer.openLink.surfaceRect().x)
    Swag.require(Utf8.startsWith(explorer.footLabel.text(), explorer.footCount.toString()))

    // The links act as the commands do: Compare opens the two files in a scene of their own.
    let scenes = workspace.scenes.count
    host.clickWnd(explorer.compareLink)
    Swag.require(workspace.scenes.count == scenes + 1)
}

// The narrowest cell gives up the history, the pin and the tools' words before the folder's name.
#test
{
    var host: Testing.HeadlessHost
    let window   = headerExplorer(ref host, ["alpha.txt", "beta.txt"], width: 200)
    let explorer = unwrap window.explorer
    explorer.setMode(.Medium)
    window.applyLayout()
    explorer.layoutTools()
    Swag.require(explorer.upButton.isVisible() and not explorer.forwardButton.isVisible())
    Swag.require(explorer.modeMenu.isVisible())
    Swag.require(explorer.address.isVisible() and explorer.address.position.width >= Explorer.CrumbMinimum)
    Swag.require(explorer.address.surfaceRect().right() <= explorer.tools.surfaceRect().x)
}

// Tiles have no column header: the sort anchor names the order and leaves in Details.
#test
{
    var host: Testing.HeadlessHost
    let window   = headerExplorer(ref host, ["alpha.txt", "beta.txt"])
    let explorer = unwrap window.explorer
    explorer.setMode(.Medium)
    window.applyLayout()
    Swag.require(explorer.sortButton.isVisible())
    Swag.require(Utf8.startsWith(explorer.sortButton.text(), appStrings().explore_Name))

    explorer.sortBy(3, true)
    Swag.require(Utf8.startsWith(explorer.sortButton.text(), appStrings().explore_Modified))
    Swag.require(Utf8.endsWith(explorer.sortButton.text(), "\u2193"))

    explorer.setMode(.Details)
    window.applyLayout()
    Swag.require(not explorer.sortButton.isVisible())
}

// The foot ends on the room left on the volume of the folder, read once per folder.
#test
{
    g_ExplorerReadsFreeSpace = true
    defer g_ExplorerReadsFreeSpace = false
    var host: Testing.HeadlessHost
    let window   = headerExplorer(ref host, ["alpha.txt", "beta.txt"])
    let explorer = unwrap window.explorer
    explorer.folder = Env.getSpecialDirectory(.Temp)
    explorer.refreshFoot()
    Swag.require(explorer.freeSpace > 0 and explorer.footSpace.isVisible())
    Swag.require(explorer.footLabel.surfaceRect().right() <= explorer.footSpace.surfaceRect().x)
    Swag.require(explorer.footSpace.surfaceRect().right() <= explorer.foot.surfaceRect().right())
}
