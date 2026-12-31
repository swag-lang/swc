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

// The View button keeps its options glyph and no caption in every listing mode.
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
        Swag.require(explorer.modeMenu.icon.index == cast(s32, ThemeIcons.Options))
    }

    // At full width the view, sort and match controls have their own anchors.
    let text  = appStrings()
    let sheet = explorer.createViewOptionsSheet()
    defer sheet.destroy()
    sheet.refresh()
    Swag.require(explorer.viewButton.isLocallyVisible())
    Swag.require(not sheet.activateRow(text.explore_View))
    Swag.require(not sheet.activateRow(text.explore_Name))
    Swag.require(not sheet.activateRow(text.ui_SearchOptions))
    Swag.require(sheet.activateRow(text.explore_FilterByType))

    // The view button names the view in force and follows it.
    for mode in [ExplorerMode.Names, .Details]
    {
        let views = OptionSheet.View.create(explorer.viewButton, func|explorer|(page) { explorer.describeModeOptions(page) }, owner: explorer)
        defer views.destroy()
        views.refresh()
        let label = mode == .Names ? text.explore_Names : text.explore_Details
        Swag.require(views.activateRow(label))
        host.fireTimers()
        window.applyLayout()
        Swag.require(explorer.mode == mode and explorer.viewButton.text() == label)
    }
}

// The header controls stay within the Explorer pane as it narrows, with or without a filter.
#test
{
    for width in [200, 280, 320, 380, 440, 520, 640, 960]
    {
        var host: Testing.HeadlessHost
        let window   = headerExplorer(ref host, ["alpha.txt", "beta.txt"], width)
        let explorer = unwrap window.explorer
        explorer.setMode(.Medium)
        window.applyLayout()

        for language in [ReferenceLanguage, "fr"]
        {
            expect host.app.setLanguage(language)
            host.notify(.LanguageChanged)
            for mode in [ExplorerMode.Names, .Details, .Small, .Medium, .Large]
            {
                explorer.setMode(mode)
                explorer.sortBy(3, true)
                for open in [false, true]
                {
                    explorer.filterOpen = open
                    explorer.layoutTools()
                    window.applyLayout()

                    let header = explorer.header.surfaceRect()
                    let tools  = explorer.tools.surfaceRect()
                    Swag.require(header.contains(tools))
                    if explorer.paneForm.isLocallyVisible()
                    {
                        let selector = explorer.paneForm.surfaceRect()
                        Swag.require(header.contains(selector) and selector.right() <= explorer.address.surfaceRect().x)
                    }

                    if open
                    {
                        let group = window.searchGroup.surfaceRect()
                        Swag.require(header.contains(group) and group.right() <= tools.x)
                        Swag.require(explorer.address.surfaceRect().right() <= group.x)
                    }

                    Swag.require(explorer.address.surfaceRect().right() <= tools.x)
                    if explorer.searchButton.isLocallyVisible()
                    {
                        Swag.require(tools.contains(explorer.searchButton.surfaceRect()))
                    }

                    // View, sort and options end the foot of the listing.
                    for button in [explorer.modeMenu, explorer.sortButton, explorer.viewButton] where button.isLocallyVisible()
                    {
                        Swag.require(button.surfaceRect().y >= header.bottom())
                        Swag.require(button.surfaceRect().right() <= explorer.surfaceRect().right())
                    }

                    var page: OptionSheet.Page
                    explorer.describeViewOptions(ref page)
                    var overflow = false
                    for ref row in page.rows where row.label.text == appStrings().explore_Modified
                    {
                        overflow = true
                        Swag.require(row.icon.index == cast(s32, ThemeIcons.ChevronDown))
                    }

                    var pinOffered = false
                    for ref row in page.rows where row.label.text == appStrings().explore_PinFolder
                    {
                        pinOffered = true
                    }

                    Swag.require(pinOffered)

                    let sortVisible = explorer.sortButton.isLocallyVisible()
                    Swag.require(overflow == (mode != .Details and not sortVisible))
                    if sortVisible
                    {
                        Swag.require(explorer.sortButton.text() == appStrings().explore_Modified)
                        Swag.require(explorer.sortButton.arrowPosition == .RightDownward)
                    }

                    if open
                    {
                        let field   = window.searchBox.surfaceRect()
                        let options = window.searchOptionsButton.surfaceRect()
                        Swag.require(window.searchOptionsButton.isLocallyVisible())
                        Swag.require(header.contains(field) and header.contains(options))
                        Swag.require(explorer.address.surfaceRect().right() <= field.x)
                        Swag.require(field.right() <= options.x and options.right() <= tools.x)
                    }
                }
            }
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
    Swag.require(explorer.modeMenu.isVisible() and explorer.searchButton.isVisible())
    Swag.require(header.contains(explorer.searchButton.surfaceRect()) and explorer.modeMenu.surfaceRect().y >= header.bottom())
    Swag.require(explorer.paneForm.surfaceRect().right() <= explorer.address.surfaceRect().x)
    Swag.require(explorer.address.surfaceRect().right() <= explorer.tools.surfaceRect().x)
    if explorer.queryChip.isLocallyVisible()
    {
        Swag.require(explorer.queryChip.surfaceRect().right() <= explorer.tools.surfaceRect().x)
    }
}

// Each cell navigates its own history through its own commands.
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
    func offers(window: *ViewerWindow, id: WndId)->bool => not window.sendComputeCommandStateEvent(id).disabled

    Swag.require(not offers(left, ViewerCommands.Back) and not offers(right, ViewerCommands.Back))
    Swag.require(offers(left, ViewerCommands.Up) and offers(right, ViewerCommands.Up))

    // Entering a folder in one cell enables only that cell's Back.
    first.navigate(Path.combine(root, "left/inner"))
    completeExplorer(ref host, first)
    Swag.require(offers(left, ViewerCommands.Back) and not offers(right, ViewerCommands.Back))
    Swag.require(Path.equals(second.listing.path, Path.combine(root, "right")))

    // Back takes its cell back and leaves the other where it is.
    Swag.require(left.runCommand(ViewerCommands.Back))
    completeExplorer(ref host, first)
    Swag.require(Path.equals(first.listing.path, Path.combine(root, "left")))
    Swag.require(offers(left, ViewerCommands.Forward) and not offers(right, ViewerCommands.Forward))
    Swag.require(Path.equals(second.listing.path, Path.combine(root, "right")))

    Swag.require(left.runCommand(ViewerCommands.Forward))
    completeExplorer(ref host, first)
    Swag.require(Path.equals(first.listing.path, Path.combine(root, "left/inner")))

    // Parent Folder acts on the cell it is run in.
    Swag.require(right.runCommand(ViewerCommands.Up))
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

// The narrowest cell gives up the tools' words before the folder's name.
#test
{
    var host: Testing.HeadlessHost
    let window   = headerExplorer(ref host, ["alpha.txt", "beta.txt"])
    let explorer = unwrap window.explorer
    explorer.setMode(.Medium)
    window.setPosition({window.position.x, window.position.y, 200, window.position.height})
    window.applyLayout()
    explorer.layoutTools()
    Swag.require(explorer.modeMenu.isVisible())
    Swag.require(explorer.address.isVisible() and explorer.address.position.width >= Explorer.CrumbMinimum)
    Swag.require(explorer.address.surfaceRect().right() <= explorer.tools.surfaceRect().x)
}

// The sort button names the criterion, points in its direction and leaves in Details.
#test
{
    var host: Testing.HeadlessHost
    let window   = headerExplorer(ref host, ["alpha.txt", "beta.txt"])
    let explorer = unwrap window.explorer
    explorer.setMode(.Medium)
    window.applyLayout()
    Swag.require(explorer.sortButton.isVisible())
    Swag.require(explorer.sortButton.text() == appStrings().explore_Name)
    Swag.require(explorer.sortButton.arrowPosition == .RightUpward)

    explorer.sortBy(3, true)
    Swag.require(explorer.sortButton.text() == appStrings().explore_Modified)
    Swag.require(explorer.sortButton.arrowPosition == .RightDownward)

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

// A column of the Details listing moves where the pointer drops it, and the name stays first.
#test
{
    var host: Testing.HeadlessHost
    let window   = headerExplorer(ref host, ["alpha.txt", "beta.txt"])
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    window.applyLayout()
    host.pump()

    let header = explorer.list.header
    let rect   = header.surfaceRect()
    func middle(header: *Header, rect: Math.Rectangle, position: u32)->Math.Point =>
        {rect.x + header.itemViewPositionForColumn(position) + header.itemWidthForColumn(position) * 0.5, rect.vertCenter()}

    // Type, Size: the second is dropped before the first.
    let width = header.itemWidthForColumn(2)
    host.drag(middle(header, rect, 2), {rect.x + header.itemViewPositionForColumn(1) + 4, rect.vertCenter()})
    host.pump()
    Swag.require(explorer.shownColumns[1] == cast(u32, ExplorerColumn.Size))
    Swag.require(explorer.shownColumns[2] == cast(u32, ExplorerColumn.Type))
    Swag.require(header.itemWidthForColumn(1) == width, "a column takes its width along")

    // Nothing goes before the name.
    host.drag(middle(header, rect, 1), {rect.x + 4, rect.vertCenter()})
    host.pump()
    Swag.require(explorer.shownColumns[0] == cast(u32, ExplorerColumn.Name))
    Swag.require(explorer.shownColumns[1] == cast(u32, ExplorerColumn.Size))

    explorer.resetColumns()
    Swag.require(explorer.shownColumns[1] == cast(u32, ExplorerColumn.Type))

    // A hand does not drag level: the pointer goes down over the listing and comes back.
    let name = header.itemWidthForColumn(0)
    let from = middle(header, rect, 2)
    host.moveMouse(from)
    host.mouseDown(from)
    host.moveMouse({from.x - 30, from.y + 60})
    host.moveMouse({rect.x + header.itemViewPositionForColumn(1) + 4, from.y + 60})
    host.mouseUp({rect.x + header.itemViewPositionForColumn(1) + 4, from.y + 60})
    host.pump()
    Swag.require(explorer.shownColumns[1] == cast(u32, ExplorerColumn.Size), "a drop below the header counts")
    Swag.require(header.itemWidthForColumn(0) == name, "the name keeps its width when a column moves")
}
