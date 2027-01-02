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
    explorer.setMode(.Details)
    waitMenuExplorer(host, window)
    window.applyLayout()
    return window
}

func waitMenuExplorer(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    let explorer = unwrap window.explorer
    host.pump()
    completeExplorer(host, explorer)
    host.pump()
}

// Both explorer modes keep the same navigation group with and without hidden parents.
#test
{
    checkExplorerRootMenu(false)
    checkExplorerRootMenu(true)
}

func checkExplorerRootMenu(tree: bool)
{
    for hidden in [false, true]
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host, width: 1280, height: 720)
        defer host.shutdown()
        let window = workspace.primary
        window.openExplorer(scopeTestFixtureDirectory())
        let explorer = unwrap window.explorer
        explorer.setMode(.Details)
        waitMenuExplorer(ref host, window)
        if tree
        {
            Swag.require(window.runCommand(ViewerCommands.TreeMode))
            waitMenuExplorer(ref host, window)
            Swag.require(explorer.treeMode)
        }

        let breadcrumb = explorer.address.breadcrumb
        if hidden
        {
            host.theme.setLight()
            host.notify(.ThemeChanged)
        }

        Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.Places).hidden)

        Swag.require(breadcrumb.overflowCommand == ViewerCommands.ChooseFolder)
        Swag.require(explorer.paneForm.home.isVisible() and explorer.paneForm.home.surfaceRect().right() == explorer.paneForm.button.surfaceRect().x)

        breadcrumb.clear()
        breadcrumb.maxVisibleItems = 1
        if hidden
        {
            breadcrumb.addItem("Parent")
        }
        breadcrumb.addItem("Current", hasArrow: false)
        explorer.address.refreshPath()

        var checked: bool
        host.app.sigFrame += func|host = ref host, window, hidden, ref checked|(_)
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

            Swag.require(menu.items.count == (hidden ? 6 : 4))
            if hidden
            {
                Swag.require(menu.items[0]!.name.text == "Parent" and menu.items[1]!.separator)
            }

            let start = menu.items.count - 4
            let chooseFolder = unwrap menu.items[start]
            Swag.require(chooseFolder.id == ViewerCommands.ChooseFolder and not chooseFolder.separator)
            Swag.require(chooseFolder.icon.isValid() and chooseFolder.icon.index == cast(s32, ThemeIcons.Folder))
            Swag.require(menu.items[start + 2]!.separator)
            Swag.require(menu.items.back()!.id == ViewerCommands.CopyLocation)
            let placesItem = unwrap menu.items[start + 1]
            Swag.require(placesItem.id == ViewerCommands.Places and placesItem.popup == null)
            Swag.require(placesItem.icon.isValid() and placesItem.icon.index == cast(s32, ThemeIcons.PlacePin))
            let openPlace = window.sendComputeCommandStateEvent(ViewerCommands.OpenPlace)
            Swag.require(openPlace.argumentRequired and not openPlace.disabled)
            checked = true
            let selected = host.clickPopupMenuItem(ViewerCommands.Places)
            Swag.require(selected)
        }

        host.clickWnd(explorer.paneForm.home)
        host.app.sigFrame.clear()
        Swag.require(checked)
        Swag.require(window.isExploring() and explorer.showingPlaces() and not window.home.isLocallyVisible())
        Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.Places).hidden)

        let parent = expect Path.absolute(unwrap Path.directoryName(scopeTestFixtureDirectory()))
        let opened = window.runWindowCommand(ViewerCommands.OpenPlace, [Format.toString("path: %", parent)])
        Swag.require(opened)
        waitMenuExplorer(ref host, window)
        Swag.require(Path.equals(explorer.listing.path, parent))
    }
}

// Home keeps the archive's navigation menu inside the surface in a short pane.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 780, height: 520)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("zip/archive.zip")], .Single)
    openViews(ref host, workspace)
    let window = workspace.activeDocument()
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(explorer.listing.isArchive)
    let path = explorer.address.breadcrumb
    path.clear()
    path.maxVisibleItems = 1
    for number in 20
    {
        path.addItem(Format.toString("Folder %", number + 1))
    }

    path.addItem("archive.zip", hasArrow: false)
    explorer.address.refreshPath()
    host.surfaceWnd.applyLayout()
    host.finishAnimations()

    var checked, listed: bool
    host.app.sigFrame += func|host = ref host, ref checked, ref listed|(_)
    {
        if let menu = host.capturedPopupMenu() where not checked
        {
            checked = true
            host.finishAnimations()
            let area = host.surfaceWnd.surfaceRect()
            let rect = menu.surfaceRect()
            let shadow = menu.themeMetrics().menuPopup_ShadowSize
            Swag.require(rect.x >= area.x - shadow and rect.y >= area.y - shadow and
                         rect.right() <= area.right() + shadow and rect.bottom() <= area.bottom() + shadow,
                         Format.toString("Archive Home menu % exceeds %, with % entries", rect, area, menu.items.count))
            let list = unwrap menu.items.back()
            Swag.require(list.name.text == Gui.strings().breadcrumb_ParentFolders)
            Swag.require(host.clickPopupMenuItem(unwrap list.id))
        }

        if let sheet = host.capturedOptionSheet() where not listed
        {
            listed = true
            Swag.require(sheet.page.rows.count == 20 and sheet.page.rows[19].label == "Folder 20")
            sheet.close()
        }
    }

    host.clickWnd(explorer.paneForm.home)
    host.app.sigFrame.clear()
    Swag.require(checked and listed)
}

// The menu of a folder pane holds what its header no longer shows: the history, the pin and the
// places. The root menu remains available alongside it.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 1280, height: 720)
    defer host.shutdown()
    let window = workspace.primary
    window.openExplorer(scopeTestFixtureDirectory())
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    waitMenuExplorer(ref host, window)
    Swag.require(explorer.moreButton.isLocallyVisible() and explorer.address.breadcrumb.overflowAlways)

    var checked: bool
    host.app.sigFrame += func|host = ref host, ref checked|(_)
    {
        if let menu = host.capturedPopupMenu() where not checked
        {
            func holds(menu: *MenuCtrl, id: WndId)->bool
            {
                for item in menu.items where item!.id == id
                {
                    return true
                }

                return false
            }

            for id in [ViewerCommands.Back, ViewerCommands.Forward, ViewerCommands.Up, ViewerCommands.PinFolder,
                       ViewerCommands.ChooseFolder, ViewerCommands.FolderTree, ViewerCommands.Places]
            {
                Swag.require(holds(menu, id))
            }

            Swag.require(not holds(menu, ViewerCommands.TreeMode), "the selector of the pane offers the tree")
            Swag.require(not holds(menu, ViewerCommands.TreeFiles), "only a tree lists files")
            checked = true
            Swag.require(host.clickPopupMenuItem(ViewerCommands.Places))
        }
    }

    host.clickWnd(explorer.moreButton)
    host.app.sigFrame.clear()
    Swag.require(checked)
    Swag.require(explorer.showingPlaces())
}

func selectParentInFolderPicker(host: *Testing.HeadlessHost, home: *IconButton, current, parent: string)
{
    var picked: bool
    host.clickPopupMenuItemWhenShown(ViewerCommands.ChooseFolder)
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

    host.clickWnd(home)
    host.app.sigFrame.clear()
    Swag.require(host.autoHandled and picked)
}

// Confirmation opens the chosen directory in the current Explorer.
#test
{
    var host: Testing.HeadlessHost
    let window   = openMenuExplorer(ref host)
    let explorer = unwrap window.explorer
    let current  = explorer.locationText()
    let parent   = expect Path.absolute(unwrap Path.directoryName(current))
    selectParentInFolderPicker(ref host, explorer.paneForm.home, current, parent)
    waitMenuExplorer(ref host, window)
    Swag.require(Path.equals(explorer.listing.path, parent))
}

// Both root destinations work in a file pane, even before an Explorer exists.
#test
{
    for places in [false, true]
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host, width: 900)
        defer host.shutdown()
        let file = scopeTestFixturePath("cpp/sample.cpp")
        workspace.openScene([file], .Single)
        openViews(ref host, workspace)
        let window = workspace.activeDocument()
        let home = window.paneBar.form.home
        let current = unwrap Path.directoryName(file)
        let parent = unwrap Path.directoryName(current)
        if places
        {
            host.clickPopupMenuItemWhenShown(ViewerCommands.Places)
            host.clickWnd(home)
            Swag.require(host.autoHandled and window.isExploring() and window.explorer!.showingPlaces())
        }
        else
        {
            selectParentInFolderPicker(ref host, home, current, parent)
            waitMenuExplorer(ref host, window)
            Swag.require(window.isExploring() and Path.equals(window.explorer!.listing.path, parent))
        }
    }
}

// Cancelling the folder picker leaves the filtered listing and its history in place.
#test
{
    var host: Testing.HeadlessHost
    let window = openMenuExplorer(ref host)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    window.showSearch()
    window.searchBox.setText("txt")
    let location = explorer.locationText()
    let revision = explorer.listingRevision
    let history  = explorer.history.entries.count
    let shown    = explorer.shown.count
    var cancelled: bool

    host.clickPopupMenuItemWhenShown(ViewerCommands.ChooseFolder)
    host.app.sigFrame += func|host = ref host, ref cancelled|(_)
    {
        if cancelled
        {
            return
        }

        for surface in host.app.surfaces
        {
            if surface.view() is FileDlg as picker
            {
                cancelled = true
                Swag.require(picker.closeWithResult(Dialog.BtnCancel))
                return
            }
        }
    }

    host.clickWnd(explorer.paneForm.home)
    host.app.sigFrame.clear()
    Swag.require(host.autoHandled and cancelled)
    Swag.require(window.isExploring() and window.explorer == explorer and not explorer.load.started)
    Swag.require(explorer.locationText() == location and explorer.listingRevision == revision)
    Swag.require(explorer.history.entries.count == history and explorer.shown.count == shown)
    Swag.require(explorer.filter.text() == "txt" and window.searchBox.text() == "txt")
}

// The overflow's hidden parent uses the same navigation history as a visible breadcrumb.
#test
{
    let root   = Testing.tempFilePath("scope-crumb-parent-", "")
    let parent = Path.combine(root, "Parent folder")
    let child  = Path.combine(parent, "Child folder")
    expect Directory.create(child, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(child)
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    waitMenuExplorer(ref host, window)
    let breadcrumb = explorer.address.breadcrumb
    breadcrumb.maxVisibleItems = 1
    explorer.address.refreshPath()
    window.applyLayout()

    Swag.require(breadcrumb.items.count > 1)
    var chosen: bool
    host.app.sigFrame += func|host = ref host, ref chosen|(_)
    {
        if let menu = host.capturedPopupMenu() where not chosen
        {
            var lastParent: u64
            for item, index in menu.items
            {
                if item!.separator
                {
                    break
                }

                lastParent = index
            }

            let item = unwrap menu.items[lastParent]
            Swag.require(item.name.text == "Parent folder")
            chosen = true
            Swag.require(host.clickPopupMenuItem(unwrap item.id))
        }
    }

    host.clickWnd(explorer.paneForm.home)
    host.app.sigFrame.clear()
    Swag.require(chosen)
    waitMenuExplorer(ref host, window)
    Swag.require(Path.equals(explorer.listing.path, parent) and explorer.history.canGoBack())
    explorer.goBack()
    waitMenuExplorer(ref host, window)
    Swag.require(Path.equals(explorer.listing.path, child) and explorer.history.canGoForward())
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
    explorer.setMode(.Details)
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
    let sheet = explorer.createViewOptionsSheet()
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

// Try two view modes during one opening, then dismiss the sheet with an outside press.
#test
{
    var host: Testing.HeadlessHost
    let window = openMenuExplorer(ref host)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    var tried: bool
    host.app.sigFrame += func|host = ref host, explorer, ref tried|(_)
    {
        if tried
        {
            return
        }

        if explorer.mouseCapture() is OptionSheet.View as sheet
        {
            tried = true
            let texts = appStrings()
            Swag.require(sheet.activateRow(texts.explore_Details))
            host.fireTimers()
            Swag.require(explorer.mode == .Details and sheet.depth() == 1 and not sheet.isClosed())
            Swag.require(sheet.activateRow(texts.explore_Small))
            host.fireTimers()
            Swag.require(explorer.mode == .Small and sheet.depth() == 1 and not sheet.isClosed())

            var outside = Math.Point{4, explorer.surfaceRect().bottom() - 4}
            host.surface.surfaceToScreen(ref outside)
            host.click(outside)
            Swag.require(sheet.isClosed())
        }
    }

    explorer.showViewMenu()
    host.app.sigFrame.clear()
    Swag.require(tried and explorer.mouseCapture() == null)
}

// The sort sheet uses radio choices for the criterion and one switch for the direction.
#test
{
    var host: Testing.HeadlessHost
    let window   = openMenuExplorer(ref host)
    let explorer = unwrap window.explorer
    requireSortOrder(explorer, 0, false)

    var page: OptionSheet.Page
    explorer.describeSortOptions(ref page)
    Swag.require(page.rows.count == 5)
    for index in 4
    {
        Swag.require(page.rows[index].kind == .Choice and page.rows[index].checked == (index == 0))
        Swag.require(not page.rows[index].icon.isValid())
    }

    Swag.require(page.rows[4].kind == .Toggle and not page.rows[4].checked)

    let sheet = OptionSheet.View.create(explorer.sortButton, func|explorer|(choices) { explorer.describeSortOptions(choices) }, owner: explorer)
    defer sheet.destroy()
    sheet.refresh()
    Swag.require(sheet.activateRow(appStrings().cmd_SortDescending))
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

    Swag.require(sheet.activateRow(sortCommandName(2)))
    requireSortOrder(explorer, 2, true)

    Swag.require(sheet.activateRow(appStrings().cmd_SortDescending))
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

// View commands change the listing while the options button stays fixed.
#test
{
    var host: Testing.HeadlessHost
    let window   = openMenuExplorer(ref host)
    let explorer = unwrap window.explorer
    window.sendCommandEvent(ViewerCommands.Modes[0])
    Swag.require(explorer.mode == .Details)
    Swag.require(explorer.modeMenu.text().count == 0 and explorer.modeMenu.icon.index == cast(s32, ThemeIcons.Options))
    window.sendCommandEvent(ViewerCommands.Modes[2])
    Swag.require(explorer.mode == .Medium)
    window.sendCommandEvent(ViewerCommands.Boards[1])
    Swag.require(explorer.forced and explorer.forcedBoard == .Grid and explorer.grid.board == .Grid)
    let views = OptionSheet.View.create(explorer.viewButton, func|explorer|(page) { explorer.describeModeOptions(page) }, owner: explorer)
    defer views.destroy()
    views.refresh()
    Swag.require(views.activateRow(appStrings().explore_Auto))
    host.fireTimers()
    Swag.require(explorer.modeChoice == .Auto)
    Swag.require(explorer.modeMenu.text().count == 0 and explorer.modeMenu.icon.index == cast(s32, ThemeIcons.Options))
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

// The header is one airy line: the path, then the tools at the end.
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
        Swag.require(header.height == Explorer.HeaderHeight)
        Swag.require(header.contains(address) and header.contains(tools))
        Swag.require(address.x - header.x >= Explorer.HeaderGap - 0.5)
        Swag.require(tools.x - address.right() >= Explorer.HeaderGap - 0.5)

        // The path folds its ancestors to keep air before the tools; its name alone may use it.
        let path = explorer.address.breadcrumb
        let leaf = path.items.backPtr()
        if path.items.count > 1 and not path.items[path.items.count - 2].bodyRect.isEmpty()
        {
            Swag.require(path.clientRect().right() - leaf.bodyRect.right() >= Explorer.PathGap - 0.5)
        }

        Swag.require(header.right() - tools.right() >= Explorer.HeaderGap - 0.5)
        Swag.require(explorer.scroll.surfaceRect().y >= header.bottom())
        Swag.require(explorer.modeMenu.isVisible() and
                     explorer.searchButton.isVisible() and
                     not window.searchGroup.isVisible())
        let last = explorer.moreButton.isLocallyVisible() ? explorer.moreButton : explorer.searchButton
        Swag.require(last.surfaceRect().right() == tools.right())
        Swag.require(explorer.searchButton.surfaceRect().right() <= last.surfaceRect().right())
        Swag.require(explorer.searchButton.surfaceRect().height == Explorer.ControlSize)
    }
}
