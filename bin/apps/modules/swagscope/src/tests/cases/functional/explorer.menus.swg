#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel

// Opens the test data folder in a real explorer and waits for its listing.
func openMenuExplorer(host: *Testing.HeadlessHost, width = 1280_f32)->*ViewerWindow
{
    host.setup(width, 720)
    host.surface.updateFlags(SurfaceFlags.StandardWindow | SurfaceFlags.NoShadow)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    window.openExplorer(scopeTestFixtureDirectory())

    // Menu tests do not need thumbnails; names mode keeps media preview workers out of the host.
    let explorer = unwrap window.explorer
    explorer.setMode(.Names)
    waitMenuExplorer(host, window)
    window.applyLayout()
    return window
}

func waitMenuExplorer(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    let explorer = unwrap window.explorer
    for 64
    {
        host.pump()
        if not explorer.load.started
        {
            break
        }

        explorer.load.task.wait()
    }

    host.pump()
    Swag.require(not explorer.load.started)
}

// The overflow menu keeps the folder picker and the page of the places within reach beside the
// address. The page is the home; a place opened from it is explored again.
#test
{
    var host: Testing.HeadlessHost
    let window     = openMenuExplorer(ref host)
    let explorer   = unwrap window.explorer
    let breadcrumb = explorer.address.breadcrumb
    Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.ChooseFolder).hidden)
    Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.Places).hidden)
    Swag.require(breadcrumb.overflowAlways)

    for hidden in [true]
    {
        breadcrumb.clear()
        breadcrumb.maxVisibleItems = 1
        if hidden
        {
            breadcrumb.addItem("Parent")
        }

        breadcrumb.addItem("Current", hasArrow: false)
        explorer.address.refreshPath()
        let rect  = breadcrumb.surfaceRect()
        var point = Math.Point{rect.x + breadcrumb.themeMetrics().control_DialogHeight * 0.5, rect.vertCenter()}
        host.surface.surfaceToScreen(ref point)

        var checked: bool
        host.app.sigFrame += func|host = ref host, window, ref checked, hidden|(_)
        {
            if checked
            {
                return
            }

            let menu = host.capturedPopupMenu()
            if not menu
            {
                return
            }

            Swag.require(menu.items.count == (hidden ? 5 : 3))
            if hidden
            {
                Swag.require(menu.items[0]!.name.text == "Parent" and menu.items[1]!.separator)
            }

            let chooseFolder = unwrap (hidden ? menu.items[2] : menu.items[0])
            Swag.require(chooseFolder.id == ViewerCommands.ChooseFolder)
            let placesItem = unwrap menu.items.back()
            Swag.require(placesItem.id == ViewerCommands.Places and placesItem.popup == null)
            let openPlace = window.sendComputeCommandStateEvent(ViewerCommands.OpenPlace)
            Swag.require(openPlace.argumentRequired and not openPlace.disabled)
            checked = true
            Swag.require(host.dismissPopupMenu())
        }

        host.click(point)
        host.app.sigFrame.clear()
        Swag.require(checked)
    }

    Swag.require(window.runWindowCommand(ViewerCommands.Places, []))
    Swag.require(not window.isExploring() and window.home.isLocallyVisible())
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.Places).hidden)

    let parent = Path.directoryName(scopeTestFixtureDirectory()) orelse ""
    var normalizedParent = String.from(parent)
    Path.normalize(ref normalizedParent)
    Swag.require(window.runWindowCommand(ViewerCommands.OpenPlace, [Format.toString("--path=%", parent)]))
    waitMenuExplorer(ref host, window)
    Swag.require(Path.equals(explorer.listing.path, normalizedParent.toString()),
                 Format.toString("listing %, requested %, expected %", explorer.listing.path, explorer.requested, normalizedParent))
}

func selectParentInFolderPicker(host: *Testing.HeadlessHost, window: *ViewerWindow, current, parent: string)
{
    var picked: bool
    host.app.sigFrame += func|host, ref picked, current, parent|(_)
    {
        if picked
        {
            return
        }

        for surface in host.app.surfaces
        {
            if surface.view() is FileDlg as picker
            {
                Swag.require(picker.options.mode == .SelectFolder)
                Swag.require(Path.equals(picker.browser.currentFolder, current))
                Swag.require(picker.browser.setCurrentFolder(parent))
                Swag.require(Path.equals(picker.selectedPath(), parent))
                picked = true
                Swag.require(picker.closeWithResult(Dialog.BtnOk))
                return
            }
        }
    }

    window.sendCommandEvent(ViewerCommands.ChooseFolder)
    host.app.sigFrame.clear()
    Swag.require(picked)
}

// Confirmation opens the chosen directory in the current Explorer.
#test
{
    var host: Testing.HeadlessHost
    let window   = openMenuExplorer(ref host)
    let explorer = unwrap window.explorer
    let current  = explorer.locationText()
    let parent   = expect Path.absolute(unwrap Path.directoryName(current))
    selectParentInFolderPicker(ref host, window, current, parent)
    waitMenuExplorer(ref host, window)
    Swag.require(Path.equals(explorer.listing.path, parent))
}

// Context actions follow the clicked breadcrumb or entry in both listing presentations.
#test
{
    let scratch = Testing.tempFilePath("scope-explorer-path-", "")
    let root    = Path.combine(scratch, "Parent")
    let folder  = Path.combine(root, "Folder")
    let file    = Path.combine(folder, "File.txt")
    expect Directory.create(scratch)
    defer discard catch Directory.delete(scratch, recurse: true)
    expect Directory.create(root)
    expect Directory.create(folder)
    expect File.writeAllText(file, "A file to locate")

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    shipFrame(ref host)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.setMode(.Names)
    waitMenuExplorer(ref host, window)
    window.applyLayout()

    var postedActions: u32
    window.hookOnEvent = func|ref postedActions|(_, evt)
    {
        if evt is CommandEvent as command where command.id == ViewerCommands.CopyLocation or command.id == ViewerCommands.CopyPath
        {
            postedActions += 1
        }

        return false
    }

    defer window.hookOnEvent = null

    let breadcrumb = explorer.address.breadcrumb
    for index in breadcrumb.items.count - 2 until breadcrumb.items.count
    {
        var point = breadcrumb.localToSurface(breadcrumb.items[index].bodyRect.center())
        host.surface.surfaceToScreen(ref point)
        Swag.require(host.mouseTargetAt(point) == breadcrumb)
        let previousActions = postedActions
        host.clickPopupMenuItemWhenShown(ViewerCommands.CopyLocation)
        host.click(point, .Right)
        let intended = index + 1 == breadcrumb.items.count ? folder : root
        Swag.require(host.autoHandled)
        Swag.require(postedActions == previousActions + 1)
        Swag.require(Path.equals(Clipboard.getString(), intended), Format.toString("copied %, expected %", Clipboard.getString(), intended))
    }

    for mode in [ExplorerMode.Details, .Medium]
    {
        explorer.setMode(mode)
        window.applyLayout()
        var point = mode == .Details ? explorer.list.listView.localToSurface(Math.Point{50, explorer.list.lineHeight() * 0.5}) :
                    explorer.grid.localToSurface(explorer.grid.tileRect(0).center())
        host.surface.surfaceToScreen(ref point)
        let previousActions = postedActions
        host.clickPopupMenuItemWhenShown(ViewerCommands.CopyPath)
        host.click(point, .Right)
        Swag.require(host.autoHandled and Path.equals(Clipboard.getString(), file))
        Swag.require(postedActions == previousActions + 1)
        Swag.require(window.currentFile.isEmpty())
    }

    let previousActions = postedActions
    window.sendCommandEvent(ViewerCommands.CopyLocation)
    Swag.require(Path.equals(Clipboard.getString(), folder))
    window.sendCommandEvent(ViewerCommands.CopyPath)
    Swag.require(Path.equals(Clipboard.getString(), file))
    Swag.require(postedActions == previousActions + 2)
}

// Chooses `rows` one after the other in the view options sheet the View button opens, through
// the sheet's own rows.
func chooseInViewSheet(explorer: *Explorer, rows: [..] const string)
{
    let sheet = OptionSheet.View.create(explorer.modeMenu, func|explorer|(page) { explorer.describeViewOptions(page) }, owner: explorer)
    sheet.refresh()
    for row in rows
    {
        Swag.require(sheet.activateRow(row))
    }

    sheet.destroy()
}

// Checks the order in force.
func requireSortOrder(explorer: *Explorer, column: u32, descending: bool)
{
    Swag.require(explorer.sortColumn == column and explorer.descending == descending)
}

// A choice made in the sort page of the view options takes effect once, whatever the order
// already was: choosing the descending order really reverses the listing.
#test
{
    var host: Testing.HeadlessHost
    let window   = openMenuExplorer(ref host)
    let explorer = unwrap window.explorer
    requireSortOrder(explorer, 0, false)

    chooseInViewSheet(explorer, [appStrings().explore_Sort, appStrings().cmd_SortDescending])
    waitMenuExplorer(ref host, window)
    requireSortOrder(explorer, 0, true)
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.SortDescending).checked)
    var files: Array!{String}
    for index in explorer.shown where explorer.entries[index].directory
    {
        files.add(explorer.entries[index].name)
    }

    Swag.require(files.count > 2)
    for index in 1 until files.count
    {
        Swag.require(Text.compareNames(files[index - 1], files[index]) >= 0)
    }

    chooseInViewSheet(explorer, [appStrings().explore_Sort, sortCommandName(2)])
    waitMenuExplorer(ref host, window)
    requireSortOrder(explorer, 2, true)

    chooseInViewSheet(explorer, [appStrings().explore_Sort, appStrings().cmd_SortAscending])
    waitMenuExplorer(ref host, window)
    requireSortOrder(explorer, 2, false)
}

// The kinds a folder narrows to are chosen in the view options, and a chip names the kind in
// force until it is pressed.
#test
{
    var host: Testing.HeadlessHost
    let window   = openMenuExplorer(ref host)
    let explorer = unwrap window.explorer
    Swag.require(not explorer.kindChip.isLocallyVisible())

    chooseInViewSheet(explorer, [appStrings().explore_FilterByType, appStrings().explore_FilterImages])
    waitMenuExplorer(ref host, window)
    Swag.require(explorer.kindFilter == .Images)
    Swag.require(explorer.kindChip.isLocallyVisible() and explorer.kindChip.text.toString() == appStrings().explore_FilterImages)
    Swag.require(explorer.kindChip.surfaceRect().right() <= explorer.tools.surfaceRect().x)
    Swag.require(explorer.address.surfaceRect().right() <= explorer.kindChip.surfaceRect().x)

    host.clickWnd(explorer.kindChip)
    Swag.require(explorer.kindFilter == .All and not explorer.kindChip.isLocallyVisible())
}

// The view menu changes the view once, and its icon follows the mode without taking header width.
#test
{
    var host: Testing.HeadlessHost
    let window   = openMenuExplorer(ref host)
    let explorer = unwrap window.explorer
    window.sendCommandEvent(ViewerCommands.Modes[1])
    Swag.require(explorer.mode == .Details)
    Swag.require(explorer.modeMenu.text().count == 0 and explorer.modeMenu.icon == window.explorerModeIcon(.Details))
    window.sendCommandEvent(ViewerCommands.Modes[3])
    Swag.require(explorer.mode == .Medium)
    window.sendCommandEvent(ViewerCommands.Boards[1])
    Swag.require(explorer.forced and explorer.forcedBoard == .Grid and explorer.grid.board == .Grid)
    Swag.require(explorer.modeMenu.text().count == 0 and explorer.modeMenu.icon == window.explorerModeIcon(.Medium))

    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.ThumbnailCrops[0]).checked)
    let settings    = explorer.previewSettings
    var glyphs: Array!{s32}
    let otherGroups = [cast([..] const string, ViewerCommands.Modes),
                       cast([..] const string, ViewerCommands.Boards),
                       cast([..] const string, ViewerCommands.Artwork)]
    for commands in otherGroups
    {
        for command in commands
        {
            let state = window.sendComputeCommandStateEvent(command)
            if not state.hidden and state.icon.isValid()
            {
                glyphs.add(state.icon.index)
            }
        }
    }

    for command, index in ViewerCommands.ThumbnailCrops
    {
        window.sendCommandEvent(command)
        let state = window.sendComputeCommandStateEvent(command)
        Swag.require(state.checked and not state.hidden and state.name == thumbnailCropNames()[index])
        Swag.require(state.icon.isValid() and not glyphs.contains(state.icon.index))
        glyphs.add(state.icon.index)
        Swag.require(explorer.thumbnailCrop == ThumbnailCropModes[index] and explorer.previewSettings == settings)
        window.lens.open(state.name)
        var found = false
        for section in window.lens.results.sections
        {
            for entry in section!.entries where entry.id == command
            {
                found = true
            }
        }

        Swag.require(found)
        window.lens.close()
    }
}

// A folder of films keeps its choice of online artwork or local previews in the view menu when
// the tiles are forced into a grid: the choice still decides what the grid shows.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: true)
    let explorer = unwrap window.explorer
    for name in ["One.mkv", "Two.mkv", "Three.mkv"]
    {
        explorer.entries.add({name: name, path: name, attempted: true})
    }

    explorer.fill()
    Swag.require(explorer.grid.board == .Posters and explorer.showsMedia())
    explorer.forceBoard(true, .Grid)
    Swag.require(explorer.grid.board == .Grid and explorer.showsMedia())
    for command in ViewerCommands.Artwork
    {
        Swag.require(not window.sendComputeCommandStateEvent(command).hidden)
    }

    explorer.entries.clear()
    explorer.entries.add({name: "notes.txt", path: "notes.txt", attempted: true})
    explorer.fill()
    Swag.require(not explorer.showsMedia())
    for command in ViewerCommands.Artwork
    {
        Swag.require(window.sendComputeCommandStateEvent(command).hidden)
    }
}

// The header is one airy line: the navigation of the cell, the path, then the tools at the end.
#test
{
    for width in [ViewerWindow.MinWidth, 1280_f32]
    {
        var host: Testing.HeadlessHost
        let window   = openMenuExplorer(ref host, width)
        let explorer = unwrap window.explorer
        let address  = explorer.address.surfaceRect()
        let tools    = explorer.tools.surfaceRect()
        let header   = explorer.header.surfaceRect()
        let up       = explorer.upButton.surfaceRect()
        Swag.require(header.height == Explorer.HeaderHeight)
        Swag.require(header.contains(address) and header.contains(tools) and header.contains(up))
        Swag.require(address.x - up.right() >= Explorer.HeaderGap - 0.5)
        Swag.require(tools.x - address.right() >= Explorer.HeaderGap - 0.5)
        Swag.require(explorer.backButton.surfaceRect().right() <= explorer.forwardButton.surfaceRect().x)
        Swag.require(explorer.forwardButton.surfaceRect().right() <= up.x)
        Swag.require(explorer.backButton.surfaceRect().x - header.x >= Explorer.HeaderGap - 0.5)
        Swag.require(header.right() - tools.right() >= Explorer.HeaderGap - 0.5)
        Swag.require(explorer.scroll.surfaceRect().y >= header.bottom())
        Swag.require(explorer.modeMenu.isVisible() and
                     explorer.searchButton.isVisible() and
                     not window.searchGroup.isVisible())
        Swag.require(explorer.searchButton.surfaceRect().right() == tools.right())
        Swag.require(explorer.searchButton.surfaceRect().height == Explorer.ControlSize)
    }
}
