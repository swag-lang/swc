#global private

using Core, Gui

internal func completeTreeSelection(host: *Testing.HeadlessHost, tree: *ExplorerFolderTree, name: string)
{
    Threading.waitUntil(Format.toString("The tree did not reveal %", name), func|host, tree, name|()->bool
    {
        host.pump()
        let line = tree.list.selectedLine()
        return line and line.itemAt(0).name.text == name and not tree.hasPendingWork()
    })
}

// Gives the tree `drives` in place of the drives of the machine, from a file kept in `folder`.
// They can change while the tree is open.
internal func setTreeDrives(window: *ViewerWindow, folder: string, drives: [..] const string)
{
    var text: String
    for drive in drives
    {
        text += drive
        text += "\n"
    }

    window.home.useDrives = true
    window.home.driveList = Path.combine(folder, "Drives.txt")
    expect File.writeAllText(window.home.driveList, text)
}

// Lets the tree follow the disk, and nothing else, until `isReached` holds.
func followTree(host: *Testing.HeadlessHost, tree: *ExplorerFolderTree, isReached: func||()->bool, wanted: string)
{
    Threading.waitUntil(wanted, func|host, tree, ref isReached|()->bool
    {
        host.pump()
        if isReached() and not tree.hasPendingWork()
        {
            return true
        }

        host.fireTimer(tree.timer)
        return false
    })
}

// Writes the visible rows, one by line, indented by level.
func treeText(tree: *ExplorerFolderTree)->String
{
    var result: #returntype
    for row in tree.list.lineCount()
    {
        let line = unwrap tree.list.lineAt(cast(u32, row))
        for _ in line.level
        {
            result += "-"
        }

        result += line.itemAt(0).name.text
        result += "\n"
    }

    return result
}

internal func treeFolder(tree: *ExplorerFolderTree, path: string)->maybe *ListLine
{
    for row in tree.list.lineCount()
    {
        let line  = unwrap tree.list.lineAt(cast(u32, row))
        let entry = ref tree.entries[line.index]
        if not entry.shortcut and Path.equals(entry.path, path)
        {
            return line
        }
    }

    return null
}

func treeShortcut(tree: *ExplorerFolderTree, path: string)->*ListLine
{
    for row in tree.list.lineCount()
    {
        let line  = unwrap tree.list.lineAt(cast(u32, row))
        let entry = ref tree.entries[line.index]
        if entry.shortcut and Path.equals(entry.path, path)
        {
            return line
        }
    }

    Swag.require(false, Format.toString("The tree has no shortcut to %", path))
    unreachable
}

func rowOf(tree: *ExplorerFolderTree, line: *ListLine)->u32
{
    for row in tree.list.lineCount() where tree.list.lineAt(cast(u32, row)) == line
    {
        return cast(u32, row)
    }

    Swag.require(false, "The row is not visible")
    return Swag.U32.Max
}

func rowPoint(host: *Testing.HeadlessHost, tree: *ExplorerFolderTree, line: *ListLine)->Math.Point
{
    let row = rowOf(tree, line)
    tree.list.ensureVisibleLine(row)
    var point = tree.list.listView.localToSurface(tree.list.cellTextRect(row, 0).center())
    host.surface.surfaceToScreen(ref point)
    return point
}

func waitFolder(host: *Testing.HeadlessHost, tree: *ExplorerFolderTree, path: string)
{
    followTree(host, tree, func|tree, path|()->bool => treeFolder(tree, path) != null, Format.toString("The tree does not show %", path))
}

func waitNoFolder(host: *Testing.HeadlessHost, tree: *ExplorerFolderTree, path: string)
{
    followTree(host, tree, func|tree, path|()->bool => treeFolder(tree, path) == null, Format.toString("The tree still shows %", path))
}

// Waits for the selection to reach the folder at `path`, on its own row.
func completeFolderSelection(host: *Testing.HeadlessHost, tree: *ExplorerFolderTree, path: string)
{
    followTree(host,
               tree,
               func|tree, path|()->bool
               {
                   let line = tree.list.selectedLine()
                   return line != null and line == treeFolder(tree, path)
               },
               Format.toString("The selection did not reach %", path))
}

func openTree(host: *Testing.HeadlessHost, window: *ViewerWindow, folder: string)->*ExplorerFolderTree
{
    window.openExplorer(folder)
    completeExplorer(host, unwrap window.explorer)
    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    let tree = unwrap window.workspace!.folderTreeWindow()!.explorer!.folderTree
    tree.pace = {listing: 20, drives: 20}
    completeFolderSelection(host, tree, folder)
    return tree
}

func treeRow(tree: *ExplorerFolderTree, name: string)->u32
{
    for row in tree.list.lineCount()
    {
        if tree.list.lineAt(cast(u32, row))!.itemAt(0).name.text == name
        {
            return cast(u32, row)
        }
    }

    Swag.require(false, Format.toString("The tree has no visible row for %", name))
    return Swag.U32.Max
}

func treeRowPoint(host: *Testing.HeadlessHost, tree: *ExplorerFolderTree, name: string)->Math.Point
{
    let row = treeRow(tree, name)
    tree.list.ensureVisibleLine(row)
    var point = tree.list.listView.localToSurface(tree.list.cellTextRect(row, 0).center())
    host.surface.surfaceToScreen(ref point)
    return point
}

// Both views are Explorer cells. The tree opens folders in the linked listing and
// follows the listing's own navigation without taking its place.
#test
{
    let root    = Testing.tempFilePath("scope-folder-tree-", "")
    let library = Path.combine(root, "Library")
    let reports = Path.combine(library, "Projects", "Reports")
    let photos  = Path.combine(library, "Photos")
    expect Directory.create(reports, recurse: true)
    expect Directory.create(photos)
    defer catch Directory.delete(root, recurse: true)
    expect File.writeAllText(Path.combine(reports, "Notes.txt"), "Scope")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    window.openExplorer(reports)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Details)
    window.togglePinnedFolder(library)
    let commands = expect window.lens.listMcpCommands(#raw """{"query":"scope.explore.folderTree"}""")
    Swag.require(Utf8.contains(commands, ViewerCommands.FolderTreeRead))
    Swag.require(Utf8.contains(commands, appStrings().help_FolderTree))
    let request = expect window.lens.runMcpCommand(#raw """{"name":"scope.explore.folderTree"}""")
    Swag.require(Utf8.contains(request, "queued"))
    host.pumpPostedEvents()
    let scene        = unwrap workspace.scene()
    let treeWindow   = unwrap workspace.folderTreeWindow()
    let treeExplorer = unwrap treeWindow.explorer
    let tree         = unwrap treeExplorer.folderTree
    Swag.require(scene.views.count == 2 and scene.links.explorer and scene.linked)
    Swag.require(scene.views[scene.viewInCell(0)].document == treeWindow)
    Swag.require(scene.views[scene.viewInCell(1)].document == window)
    Swag.require(treeExplorer.treeMode and treeExplorer.closeButton.isLocallyVisible())
    Swag.require(explorer.paneForm.isLocallyVisible() and
                 explorer.paneForm.position.x == 0 and
                 explorer.paneForm.position.right() <= explorer.address.position.x)
    completeTreeSelection(ref host, tree, "Reports")
    let reading = expect window.lens.runMcpCommand(#raw """{"name":"scope.explore.folderTree.get","target":"scope.explorer"}""")
    Swag.require(Utf8.contains(reading, #raw """"open":true""") and Utf8.contains(reading, #raw """"visible":true"""))
    Swag.require(explorer.list.isVisible() and treeWindow.position.right() <= window.position.x)
    Swag.require(explorer.shown.count == 1 and explorer.entries[explorer.shown[0]].name == "Notes.txt")

    host.click(treeRowPoint(ref host, tree, "Photos"))
    completeExplorer(ref host, explorer)
    completeTreeSelection(ref host, tree, "Photos")
    Swag.require(Path.equals(explorer.listing.path, photos))
    explorer.goBack()
    completeExplorer(ref host, explorer)
    completeTreeSelection(ref host, tree, "Reports")
    explorer.goForward()
    completeExplorer(ref host, explorer)
    completeTreeSelection(ref host, tree, "Photos")

    host.clickPopupMenuItemWhenShown(ViewerCommands.CopyLocation)
    host.click(treeRowPoint(ref host, tree, "Reports"), .Right)
    Swag.require(host.autoHandled and Path.equals(Clipboard.getString(), reports))
    Swag.require(Path.equals(explorer.listing.path, photos))
    Swag.require(tree.list.selectedLine()!.itemAt(0).name.text == "Photos")

    tree.list.setFocus()
    tree.list.setFocusedIndex(treeRow(tree, "Reports"))
    host.keyPress(.Return)
    completeExplorer(ref host, explorer)
    completeTreeSelection(ref host, tree, "Reports")
    Swag.require(Path.equals(explorer.listing.path, reports) and tree.isAncestorOf(treeWindow.focusedWindow()))

    let projectRow = treeRow(tree, "Projects")
    let project    = unwrap tree.list.lineAt(projectRow)
    let rect       = tree.list.cellTextRect(projectRow, 0)
    let metrics    = tree.themeMetrics()
    let chevron    = rect.x - tree.list.iconSize - metrics.iconText_Margin - metrics.list_ExpandSize * 0.5
    var foldPoint  = tree.list.listView.localToSurface(Math.Point{chevron, rect.vertCenter()})
    host.surface.surfaceToScreen(ref foldPoint)
    host.click(foldPoint)
    Swag.require(not project.expanded and Path.equals(explorer.listing.path, reports))
    let newFolder = Path.combine(library, "Projects", "Exports")
    expect Directory.create(newFolder)
    window.openExplorer(newFolder)
    completeExplorer(ref host, explorer)
    completeTreeSelection(ref host, tree, "Exports")

    workspace.selectView(scene.viewInCell(1))
    workspace.toggleMaximized()
    Swag.require(not treeWindow.isVisible())
    window.openExplorer(reports)
    completeExplorer(ref host, explorer)
    workspace.toggleMaximized()
    completeTreeSelection(ref host, tree, "Reports")

    let width = treeWindow.position.width
    scene.split = 0.39
    workspace.layoutScene()
    Swag.require(treeWindow.position.width > width and tree.isVisible())
    host.clickWnd(treeExplorer.closeButton)
    Swag.require(scene.views.count == 2 and not treeWindow.isExploring())
    host.finishAnimations()
    host.clickWnd(treeWindow.home.empty!.closePane)
    Swag.require(workspace.folderTreeWindow() == null and scene.views.count == 1 and scene.layout == .Single)
    Swag.require(workspace.activeDocument() == window and Path.equals(explorer.requested, reports))
    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    Swag.require(workspace.folderTreeWindow() and scene.views.count == 2)
    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    Swag.require(not workspace.folderTreeWindow() and scene.views.count == 1)
}

// Drives discovered for Places also appear in the tree. The Places page clears its current
// folder mark, and going back restores it while a missing favorite stays reachable.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window    = workspace.primary
    let directory = expect Path.absolute(scopeTestFixtureDirectory())
    let root      = Path.directoryName(directory) orelse ""
    let name      = Path.fileName(directory) orelse directory.toString()
    let missing   = Testing.tempFilePath("scope-tree-missing-", "")
    let settings  = Testing.tempFilePath("scope-tree-settings-", "")
    expect Directory.create(settings)
    defer catch Directory.delete(settings, recurse: true)
    setTreeDrives(window, settings, [root])
    window.togglePinnedFolder(missing)
    window.togglePinnedFolder(directory)
    window.openExplorer(directory)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    let tree = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
    completeTreeSelection(ref host, tree, name)
    let driveHeading = treeRow(tree, appStrings().home_Drives)
    let driveRow     = rowOf(tree, unwrap treeFolder(tree, root))
    let drive        = unwrap tree.list.lineAt(driveRow)
    Swag.require(driveHeading < driveRow and not drive.parent and drive.canExpand())
    Swag.require(drive.itemAt(0).icon.index == cast(s32, ThemeIcons.Drive))
    window.unpinFolder(missing)
    window.unpinFolder(directory)
    completeTreeSelection(ref host, tree, name)
    Swag.require(window.runCommand(ViewerCommands.Places))
    Swag.require(explorer.showingPlaces() and tree.isLocallyVisible() and not tree.list.selectedLine())
    host.click(treeRowPoint(ref host, tree, name))
    completeExplorer(ref host, explorer)
    Swag.require(not explorer.showingPlaces() and Path.equals(explorer.requested, directory))
    explorer.goBack()
    Swag.require(explorer.showingPlaces())
    explorer.goBack()
    completeExplorer(ref host, explorer)
    completeTreeSelection(ref host, tree, name)
}

// Pinning a different folder must leave the visible branch, selection and scroll in place.
#test
{
    let root = Testing.tempFilePath("scope-tree-pin-scroll-", "")
    expect Directory.create(root, recurse: true)
    defer catch Directory.delete(root, recurse: true)
    for i in 30
    {
        expect Directory.create(Path.combine(root, Format.toString("Folder %", i)))
    }

    let current   = Path.combine(root, "Folder 18")
    let pinned    = Path.combine(root, "Folder 19")
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, height: 420)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    window.openExplorer(current)
    completeExplorer(ref host, unwrap window.explorer)
    window.togglePinnedFolder(root)
    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    let tree = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
    completeTreeSelection(ref host, tree, "Folder 18")

    let target = treeRowPoint(ref host, tree, "Folder 19")
    tree.list.setFocusedIndex(treeRow(tree, "Folder 19"), ensureVisible: false)
    let first  = tree.list.firstVisibleLineIndex()
    let anchor = String.from(tree.list.lineAt(first)!.itemAt(0).name.text)
    let offset = tree.list.scrollWnd.scrollPosition().y - cast(f32, first) * tree.list.lineHeight()

    host.clickPopupMenuItemWhenShown(ViewerCommands.PinFolder)
    host.click(target, .Right)
    Swag.require(host.autoHandled and window.isFolderPinned(pinned))
    Swag.require(not window.isFolderPinned(current))
    Swag.require(tree.list.selectedLine()!.itemAt(0).name.text == "Folder 18")
    Swag.require(tree.list.focusedLine()!.parent and tree.list.focusedLine()!.itemAt(0).name.text == "Folder 19")
    let updated = tree.list.firstVisibleLineIndex()
    Swag.require(tree.list.lineAt(updated)!.itemAt(0).name.text == anchor)
    Swag.require(tree.list.scrollWnd.scrollPosition().y - cast(f32, updated) * tree.list.lineHeight() == offset)
}

// Opening the left pane at a drive root still offers the system and recent folders.
#test
{
    let base   = Testing.tempFilePath("scope-places-from-drive-", "")
    let papers = Path.combine(base, "Papers")
    let recent = Path.combine(base, "Recent Visit")
    let pinned = Path.combine(base, "Favorite")
    expect Directory.create(papers, recurse: true)
    expect Directory.create(recent)
    expect Directory.create(pinned)
    defer catch Directory.delete(base, recurse: true)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    let drive  = base.toString()
    setTreeDrives(window, base, [drive])
    window.home.useSystemPlaces = true
    for kind in ViewerHomeFolders.SystemPlaceKinds
    {
        window.systemPlaces.add(kind == .UserDocuments ? papers : String{})
    }

    window.rememberExplored(recent, listed: true)
    window.togglePinnedFolder(pinned)
    window.openExplorer(drive)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)

    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    let tree = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
    completeFolderSelection(ref host, tree, drive)
    Swag.require(tree.isVisible() and Path.equals(explorer.listing.path, drive))
    Swag.require(treeRow(tree, appStrings().home_Pinned) < treeRow(tree, appStrings().home_Folders))
    Swag.require(treeRow(tree, appStrings().home_Folders) < treeRow(tree, appStrings().home_Drives))
    Swag.require(treeRow(tree, appStrings().home_Drives) < treeRow(tree, appStrings().home_RecentFolders))

    let folders   = appStrings().home_Folders
    let documents = Gui.strings().browser_Documents
    let heading   = treeRow(tree, folders)
    let visible   = tree.list.lineCount()
    let selected  = tree.list.selectedLine()
    Swag.require(not tree.list.lineAt(heading)!.canExpand())
    host.click(treeRowPoint(ref host, tree, folders))
    Swag.require(tree.list.lineCount() == visible - 1 and tree.list.selectedLine() == selected)
    host.click(treeRowPoint(ref host, tree, folders))
    Swag.require(tree.list.lineCount() == visible and tree.list.selectedLine() == selected)
    Swag.require(Path.equals(explorer.listing.path, drive))

    tree.list.setFocus()
    tree.list.setFocusedIndex(treeRow(tree, "Favorite"))
    tree.list.setFocusedIndex(heading)
    Swag.require(tree.list.focusedLine()!.itemAt(0).name.text == "Favorite")
    host.keyPress(.Down)
    Swag.require(tree.list.focusedLine()!.itemAt(0).name.text == documents)

    host.click(treeRowPoint(ref host, tree, documents))
    completeExplorer(ref host, explorer)
    Swag.require(Path.equals(explorer.listing.path, papers))

    host.click(treeRowPoint(ref host, tree, "Recent Visit"))
    completeExplorer(ref host, explorer)
    Swag.require(Path.equals(explorer.listing.path, recent))
    window.clearRecent()
    for row in tree.list.lineCount()
    {
        let line = unwrap tree.list.lineAt(cast(u32, row))
        Swag.require(line.itemAt(0).name.text != appStrings().home_RecentFolders)
    }

    Swag.require(treeRow(tree, Gui.strings().browser_Documents) < treeRow(tree, appStrings().home_Drives))
}

// A linked reader can open and close independently of the tree and its listing.
// Session restore recreates the tree in its cell and keeps the listing as its target.
#test
{
    let root   = Testing.tempFilePath("scope-tree-session-", "")
    let folder = Path.combine(root, "Archive")
    let file   = Path.combine(folder, "Record.txt")
    expect Directory.create(folder, recurse: true)
    expect File.writeAllText(file, "Archive record")
    defer catch Directory.delete(root, recurse: true)
    let settings = Testing.tempFilePath("scope-tree-session-", ".scc")
    defer catch File.delete(settings)

    scope
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host)
        defer host.shutdown()
        host.app.setStatePath(settings)
        let window = workspace.primary
        setTreeDrives(window, root, [root])
        window.openExplorer(folder)
        let explorer = unwrap window.explorer
        completeExplorer(ref host, explorer)
        window.togglePinnedFolder(root)
        Swag.require(window.runCommand(SceneCommands.ExplorerPane))
        Swag.require(window.runCommand(ViewerCommands.FolderTree))
        let scene = unwrap workspace.scene()
        let tree  = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
        completeTreeSelection(ref host, tree, "Archive")
        Swag.require(scene.views.count == 3 and scene.layout == .Columns3)

        let reader = unwrap scene.views[scene.viewInCell(2)].document
        Swag.require(workspace.openLinkedExplorerFile(window, file))
        completeQueuedViewerFile(ref host, reader)
        Swag.require(Path.equals(reader.currentFile, file))
        workspace.closeDocument(reader)
        Swag.require(scene.views.count == 3 and reader.home.isVacant())
        Swag.require(window.runCommand(SceneCommands.ExplorerPane))
        Swag.require(scene.views.count == 2 and scene.layout == .SideBySide and workspace.folderTreeWindow())
        Swag.require(window.runCommand(SceneCommands.ExplorerPane))

        let left         = unwrap workspace.folderTreeWindow()
        let leftExplorer = unwrap left.explorer
        Swag.require(left.runCommand(ViewerCommands.TreeMode))
        Swag.require(leftExplorer.showingPlaces() and leftExplorer.placesPage!.isVisible())
        Swag.require(window.runCommand(ViewerCommands.TreeMode))
        Swag.require(explorer.treeMode and not leftExplorer.treeMode)
        workspace.destroy()
        host.pump()
    }

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    setTreeDrives(workspace.primary, root, [root])
    host.app.setStatePath(settings)
    expect host.app.loadState()
    workspace.scanSavedScenes()
    workspace.restoreScenes()
    let scene      = unwrap workspace.scene()
    let window     = workspace.activeDocument()
    let explorer   = unwrap window.explorer
    let treeWindow = unwrap workspace.folderTreeWindow()
    let left       = unwrap treeWindow.explorer
    Swag.require(not left.treeMode and left.showingPlaces() and left.placesPage!.isVisible())
    Swag.require(explorer.treeMode)
    let tree = unwrap explorer.folderTree
    Swag.require(scene.layout == .Columns3 and workspace.explorerPaneOpen(window))
    Swag.require(scene.views[scene.viewInCell(0)].document == treeWindow)
    Swag.require(scene.views[scene.viewInCell(1)].document == window)
    completeExplorer(ref host, explorer)
    completeTreeSelection(ref host, tree, "Archive")

    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    Swag.require(scene.views.count == 2 and scene.layout == .SideBySide and workspace.explorerPaneOpen(window))
    Swag.require(scene.views[scene.viewInCell(0)].document == window and not workspace.folderTreeWindow())
}

struct TreeModeReading
{
    choice: ExplorerMode
    layout: ExplorerMode
}

// A single Explorer changes presentation in place and keeps its folder and listing settings.
#test
{
    let base   = Testing.tempFilePath("scope-standalone-tree-", "")
    let garden = Path.combine(base, "Garden")
    let garage = Path.combine(base, "Garage")
    expect Directory.create(garden, recurse: true)
    expect Directory.create(garage)
    defer catch Directory.delete(base, recurse: true)
    expect File.writeAllText(Path.combine(garden, "Plan.txt"), "Garden plan")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, base, [base])
    window.openExplorer(garden)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Details)
    window.togglePinnedFolder(base)

    let commands = expect window.lens.listMcpCommands(#raw """{"query":"scope.explore.mode.toggleTree"}""")
    Swag.require(Utf8.contains(commands, appStrings().help_TreeMode))
    let pending = expect window.lens.runMcpCommand(#raw """{"name":"scope.explore.mode.toggleTree"}""")
    Swag.require(Utf8.contains(pending, "queued"))
    host.pumpPostedEvents()
    let tree = unwrap explorer.folderTree
    completeTreeSelection(ref host, tree, "Garden")
    Swag.require(explorer.treeMode and not explorer.list.isVisible() and not workspace.folderTreeWindow())
    Swag.require(workspace.scene()!.views.count == 1)
    let reading = expect window.lens.runMcpCommand(#raw """{"name":"scope.explore.mode.get","target":"scope.explorer"}""")
    let mode    = expect Mcp.decode!{TreeModeReading}(reading, ["choice", "layout"])
    defer Memory.delete(mode)
    Swag.require(mode.choice == .Tree and mode.layout == .Tree, reading)

    host.click(treeRowPoint(ref host, tree, "Garage"))
    completeExplorer(ref host, explorer)
    completeTreeSelection(ref host, tree, "Garage")
    Swag.require(Path.equals(explorer.requested, garage))
    explorer.goBack()
    completeExplorer(ref host, explorer)
    completeTreeSelection(ref host, tree, "Garden")

    Swag.require(window.runCommand(ViewerCommands.TreeMode))
    Swag.require(not explorer.treeMode and not tree.isVisible() and explorer.list.isVisible())
    Swag.require(explorer.modeChoice == .Details and Path.equals(explorer.requested, garden))
    Swag.require(explorer.shown.count == 1 and explorer.entries[explorer.shown[0]].name == "Plan.txt")
}

// Creates `folders` below `root`, with everything above them.
func createFolders(root: string, folders: [..] const string)
{
    for folder in folders
    {
        expect Directory.create(Path.combine(root, folder), recurse: true)
    }
}

// Pinned, system and recent folders open a folder whose own row, under its drive, takes the
// selection, whichever way it was opened.
#test
{
    let root = Testing.tempFilePath("scope-tree-shortcuts-", "")
    createFolders(root, ["Library/Projects/Reports", "Papers/Letters", "Visited"])
    defer catch Directory.delete(root, recurse: true)
    let library = Path.combine(root, "Library")
    let reports = Path.combine(library, "Projects", "Reports")
    let papers  = Path.combine(root, "Papers")
    let visited = Path.combine(root, "Visited")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    window.home.useSystemPlaces = true
    for kind in ViewerHomeFolders.SystemPlaceKinds
    {
        window.systemPlaces.add(kind == .UserDocuments ? papers : String{})
    }

    window.rememberExplored(visited, listed: true)
    window.togglePinnedFolder(library)
    let tree     = openTree(ref host, window, reports)
    let explorer = unwrap window.explorer

    // The pinned folder holds the current one, and yet the branch opens under the drive.
    let current = unwrap tree.list.selectedLine()
    Swag.require(current.level == 3 and Path.equals(tree.entries[current.parent!.parent!.index].path, library))

    for path in [library.toString(), papers.toString(), visited.toString()]
    {
        let shortcut = treeShortcut(tree, path)
        Swag.require(not shortcut.canExpand() and not shortcut.parent)
        host.click(rowPoint(ref host, tree, shortcut))
        completeExplorer(ref host, explorer)
        completeFolderSelection(ref host, tree, path)
        Swag.require(Path.equals(explorer.requested, path))
        Swag.require(tree.list.selectedLine()!.level == 1 and shortcut.lines.isEmpty())

        // The folder is already the current one, and its row may even be folded away.
        host.click(rowPoint(ref host, tree, shortcut))
        completeFolderSelection(ref host, tree, path)
        tree.list.collapse(unwrap treeFolder(tree, root))
        Swag.require(not treeFolder(tree, path))
        host.click(rowPoint(ref host, tree, shortcut))
        completeFolderSelection(ref host, tree, path)
    }

    // The arrow keys can go through a shortcut; the selection leaves it with the keyboard, and
    // when it opens its folder.
    let shortcut = treeShortcut(tree, papers)
    tree.list.setFocus()
    tree.list.setFocusedIndex(rowOf(tree, treeShortcut(tree, library)))
    host.keyPress(.Down)
    Swag.require(tree.list.focusedLine() == shortcut)
    host.keyPress(.Right)
    Swag.require(not shortcut.expanded)
    explorer.focusContent()
    host.pump()
    Swag.require(not tree.list.listView.hasFocus())
    Swag.require(tree.list.selectedLine() == treeFolder(tree, visited), treeText(tree))

    tree.list.setFocus()
    tree.list.setFocusedIndex(rowOf(tree, shortcut))
    host.keyPress(.Return)
    completeExplorer(ref host, explorer)
    completeFolderSelection(ref host, tree, papers)
    Swag.require(tree.list.focusedLine() == treeFolder(tree, papers))
}

// Pinning or unpinning the current folder, or one above it, leaves the tree as it stands.
#test
{
    let root = Testing.tempFilePath("scope-tree-pin-current-", "")
    createFolders(root, ["Library/Projects/Reports", "Music/Live"])
    defer catch Directory.delete(root, recurse: true)
    for i in 30
    {
        expect Directory.create(Path.combine(root, "Library", Format.toString("Volume %", i)))
    }

    let library   = Path.combine(root, "Library")
    let reports   = Path.combine(library, "Projects", "Reports")
    let music     = Path.combine(root, "Music")
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, height: 420)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    let tree = openTree(ref host, window, reports)
    tree.list.expand(unwrap treeFolder(tree, music))
    let live = Path.combine(music, "Live")
    waitFolder(ref host, tree, live)

    let selected = unwrap tree.list.selectedLine()
    let anchor   = unwrap treeFolder(tree, Path.combine(library, "Volume 9"))
    tree.list.scrollWnd.setScrollPos(0, cast(f32, rowOf(tree, anchor)) * tree.list.lineHeight())
    for path in [reports.toString(), library.toString(), reports.toString(), library.toString()]
    {
        let top = cast(f32, rowOf(tree, anchor)) * tree.list.lineHeight() - tree.list.scrollWnd.scrollPosition().y
        window.togglePinnedFolder(path)
        host.pump()
        Swag.require(tree.list.selectedLine() == selected and treeFolder(tree, reports) == selected)
        Swag.require(treeFolder(tree, music)!.expanded and treeFolder(tree, live))
        Swag.require(cast(f32, rowOf(tree, anchor)) * tree.list.lineHeight() - tree.list.scrollWnd.scrollPosition().y == top)
    }
}

// Hidden folders stay out of the tree, except on the way to the current folder.
#test
{
    let root = Testing.tempFilePath("scope-tree-hidden-", "")
    createFolders(root, [".store/Inner", ".other", "Shown"])
    defer catch Directory.delete(root, recurse: true)
    let store = Path.combine(root, ".store")
    let inner = Path.combine(store, "Inner")
    let other = Path.combine(root, ".other")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    window.showHiddenItems = false
    setTreeDrives(window, root, [root])
    let tree     = openTree(ref host, window, inner)
    let selected = tree.list.selectedLine()
    Swag.require(treeFolder(tree, store) and not treeFolder(tree, other))

    // Another listing of the same branch keeps the way too.
    let added = Path.combine(root, "Added")
    expect Directory.create(added)
    waitFolder(ref host, tree, added)
    Swag.require(tree.list.selectedLine() == selected and treeFolder(tree, inner) == selected)
    Swag.require(not treeFolder(tree, other))

    let treeExplorer = unwrap workspace.folderTreeWindow()!.explorer
    treeExplorer.window.showHiddenItems = true
    treeExplorer.refreshHiddenItems()
    waitFolder(ref host, tree, other)
    Swag.require(tree.list.selectedLine() == selected)
}

// A folder reached through two drives belongs to the deepest one only, before that drive
// arrives, while it is there and after it left.
#test
{
    let root = Testing.tempFilePath("scope-tree-mount-", "")
    createFolders(root, ["media/key/Photos", "media/Other"])
    defer catch Directory.delete(root, recurse: true)
    let media  = Path.combine(root, "media")
    let key    = Path.combine(media, "key")
    let photos = Path.combine(key, "Photos")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    let tree = openTree(ref host, window, photos)
    Swag.require(tree.list.selectedLine()!.level == 3)

    func waitSelectionAt(host: *Testing.HeadlessHost, tree: *ExplorerFolderTree, path: string, level: u32)
    {
        followTree(host,
                   tree,
                   func|tree, path, level|()->bool
                   {
                       let line = treeFolder(tree, path)
                       return line != null and line.level == level and line == tree.list.selectedLine()
                   },
                   Format.toString("The selection is not at level %", level))
    }

    func requireOnePlace(tree: *ExplorerFolderTree, path: string, level: u32)
    {
        var count = 0
        for row in tree.list.lineCount()
        {
            let line = unwrap tree.list.lineAt(cast(u32, row))
            if Path.equals(tree.entries[line.index].path, path)
            {
                count += 1
                Swag.require(line.level == level)
            }
        }

        Swag.require(count == 1, treeText(tree))
    }

    for pass in 2
    {
        setTreeDrives(window, root, [root, key])
        waitSelectionAt(ref host, tree, photos, 1)
        requireOnePlace(tree, key, 0)
        requireOnePlace(tree, photos, 1)
        requireOnePlace(tree, Path.combine(media, "Other"), 2)

        // Another listing of the folder that holds the drive leaves it out too.
        let beside = Path.combine(media, Format.toString("Beside %", pass))
        expect Directory.create(beside)
        waitFolder(ref host, tree, beside)
        requireOnePlace(tree, key, 0)

        setTreeDrives(window, root, [root])
        waitSelectionAt(ref host, tree, photos, 3)
        requireOnePlace(tree, key, 2)
    }
}

// Folders created, deleted and renamed by another program show without any action here, and the
// reader's place in the tree does not move. One watch by drive, as on Windows, reports the same. The
// watches of single folders stay out of Windows, where they keep the folders above from being renamed.
#test
{
    for wholeDrive in [false, true] where wholeDrive or #os != Swag.TargetOs.Windows
    {
        let root = Testing.tempFilePath("scope-tree-live-", "")
        createFolders(root, ["Folder 1", "Folder 10/Deep/Deeper", "Folder 12", "Here", "Zone/Last"])
        defer catch Directory.delete(root, recurse: true)
        for i in 30
        {
            expect Directory.create(Path.combine(root, "Here", Format.toString("Item %", i)))
        }

        let here      = Path.combine(root, "Here")
        let deep      = Path.combine(root, "Folder 10", "Deep")
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host, height: 420)
        defer host.shutdown()
        let window = workspace.primary
        setTreeDrives(window, root, [root])
        window.openExplorer(here)
        completeExplorer(ref host, unwrap window.explorer)
        Swag.require(window.runCommand(ViewerCommands.TreeMode))
        let tree = unwrap window.explorer.folderTree
        tree.watchWholeDrives = wholeDrive
        tree.pace = {listing: 20, drives: 20}
        completeFolderSelection(ref host, tree, here)

        for path in [Path.combine(root, "Folder 10").toString(), deep.toString(), here.toString()]
        {
            waitFolder(ref host, tree, path)
            tree.list.expand(unwrap treeFolder(tree, path))
        }

        let deeper = Path.combine(deep, "Deeper")
        let item9  = Path.combine(here, "Item 9")
        waitFolder(ref host, tree, deeper)
        waitFolder(ref host, tree, item9)
        let selected = unwrap tree.list.selectedLine()
        let focused  = unwrap treeFolder(tree, item9)
        tree.list.setFocusedIndex(rowOf(tree, focused))
        tree.list.scrollWnd.setScrollPos(0, cast(f32, rowOf(tree, focused) - 2) * tree.list.lineHeight() + 7)
        func offsetOf(tree: *ExplorerFolderTree, line: *ListLine)->f32 =>
            cast(f32, rowOf(tree, line)) * tree.list.lineHeight() - tree.list.scrollWnd.scrollPosition().y
        let offset = offsetOf(tree, focused)

        func requireSamePlace(tree: *ExplorerFolderTree, selected, focused: *ListLine, offset: f32)
        {
            Swag.require(tree.list.selectedLine() == selected and tree.list.focusedLine() == focused)
            Swag.require(Math.abs(offsetOf(tree, focused) - offset) < 0.01)
            Swag.require(selected.expanded)
        }

        // Names keep their natural order: 2 comes between 1 and 10.
        let second = Path.combine(root, "Folder 2")
        expect Directory.create(second)
        waitFolder(ref host, tree, second)
        let row = rowOf(tree, unwrap treeFolder(tree, second))
        Swag.require(tree.list.lineAt(row - 1)!.itemAt(0).name.text == "Folder 1")
        Swag.require(tree.list.lineAt(row + 1)!.itemAt(0).name.text == "Folder 10")
        requireSamePlace(tree, selected, focused, offset)

        expect Directory.delete(second)
        let last = Path.combine(root, "Folder 12")
        expect Directory.delete(last)
        waitNoFolder(ref host, tree, second)
        waitNoFolder(ref host, tree, last)
        requireSamePlace(tree, selected, focused, offset)

        // A renamed folder keeps its row and the branches open below it, and goes to its new rank.
        let branch  = unwrap treeFolder(tree, Path.combine(root, "Folder 10"))
        let renamed = Path.combine(root, "Archive")
        expect File.move(renamed, Path.combine(root, "Folder 10"))
        waitFolder(ref host, tree, renamed)
        Swag.require(treeFolder(tree, renamed) == branch and branch.expanded)
        Swag.require(treeFolder(tree, Path.combine(renamed, "Deep", "Deeper")) != null)
        requireSamePlace(tree, selected, focused, offset)
        let added = Path.combine(renamed, "Deep", "Added")
        expect Directory.create(added)
        waitFolder(ref host, tree, added)
        followTree(ref host, tree, func|tree, branch|()->bool => rowOf(tree, branch) == 2, "The renamed folder is out of order")
        requireSamePlace(tree, selected, focused, offset)

        // A row for each folder and heading, whatever came and went.
        for i in 20
        {
            let passing = Path.combine(root, Format.toString("Passing %", i))
            expect Directory.create(passing)
        }

        let lastPassing = Path.combine(root, "Passing 19")
        waitFolder(ref host, tree, lastPassing)
        for i in 20
        {
            expect Directory.delete(Path.combine(root, Format.toString("Passing %", i)))
        }

        followTree(ref host, tree, func|tree|()->bool => not Utf8.contains(treeText(tree), "Passing"), "The passing folders stay")
        Swag.require(tree.entries.count == tree.list.lineCount(), treeText(tree))
        requireSamePlace(tree, selected, focused, offset)
    }
}

// A deleted current folder gives its selection to the folder above, and the Explorer goes
// where it wants.
#test
{
    let root = Testing.tempFilePath("scope-tree-gone-", "")
    createFolders(root, ["Library/Projects/Reports", "Library/Media"])
    defer catch Directory.delete(root, recurse: true)
    let library  = Path.combine(root, "Library")
    let projects = Path.combine(library, "Projects")
    let reports  = Path.combine(projects, "Reports")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    let tree     = openTree(ref host, window, reports)
    let explorer = unwrap window.explorer
    expect Directory.delete(reports)
    completeFolderSelection(ref host, tree, projects)
    Swag.require(not treeFolder(tree, reports) and tree.list.focusedLine() == tree.list.selectedLine())
    Swag.require(Path.equals(explorer.requested, reports))

    expect Directory.delete(projects)
    completeFolderSelection(ref host, tree, library)
    Swag.require(treeFolder(tree, Path.combine(library, "Media")) and Path.equals(explorer.requested, reports))

    // It comes back when the Explorer opens it again.
    expect Directory.create(reports, recurse: true)
    window.openExplorer(reports)
    completeExplorer(ref host, explorer)
    completeFolderSelection(ref host, tree, reports)
}

// A drive shows when it is plugged in and leaves with its branches, away from the others.
#test
{
    let root = Testing.tempFilePath("scope-tree-drives-", "")
    createFolders(root, ["Disk/Work/Plans", "Key/Photos/Summer"])
    defer catch Directory.delete(root, recurse: true)
    let disk = Path.combine(root, "Disk")
    let work = Path.combine(disk, "Work")
    let key  = Path.combine(root, "Key")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [disk])
    let tree     = openTree(ref host, window, work)
    let selected = tree.list.selectedLine()
    let drive    = treeFolder(tree, disk)
    Swag.require(not treeFolder(tree, key))

    setTreeDrives(window, root, [disk, key])
    waitFolder(ref host, tree, key)
    Swag.require(tree.list.selectedLine() == selected and treeFolder(tree, disk) == drive)
    tree.list.expand(unwrap treeFolder(tree, key))
    let photos = Path.combine(key, "Photos")
    waitFolder(ref host, tree, photos)
    Swag.require(tree.disks.count == 2)

    setTreeDrives(window, root, [disk])
    waitNoFolder(ref host, tree, key)
    followTree(ref host, tree, func|tree|()->bool => tree.disks.count == 1, "The drive is still followed")
    Swag.require(tree.list.selectedLine() == selected and drive!.expanded)
    Swag.require(tree.entries.count == tree.list.lineCount())

    // The current folder leaves with its drive: no other row can stand for it.
    setTreeDrives(window, root, [key])
    waitNoFolder(ref host, tree, disk)
    Swag.require(not tree.list.selectedLine() and Path.equals(window.explorer!.requested, work))
    setTreeDrives(window, root, [disk, key])
    completeFolderSelection(ref host, tree, work)
}

// A folder that can't be read says so, and reads again on demand.
#test
{
    let root = Testing.tempFilePath("scope-tree-unreadable-", "")
    createFolders(root, ["Disk/Trap/Inside", "Disk/Work"])
    defer catch Directory.delete(root, recurse: true)
    let disk   = Path.combine(root, "Disk")
    let absent = Path.combine(root, "Absent")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    let window = workspace.primary
    setTreeDrives(window, root, [disk, absent])
    let tree     = openTree(ref host, window, Path.combine(disk, "Work"))
    let selected = tree.list.selectedLine()

    func requireSentence(host: *Testing.HeadlessHost, tree: *ExplorerFolderTree, line: *ListLine)
    {
        followTree(host,
                   tree,
                   func|line|()->bool => line.lines.count == 1 and
                                         line.lines[0]!.itemAt(0).name.text == appStrings().explore_FolderUnreadable,
                   "The tree does not say that the folder can't be read")
    }

    // Only the reader asks again here, not the slow pace of the branches nothing watches.
    tree.pace.retry = 600_000

    // The keyboard asks again, in vain and then with success.
    let drive = unwrap treeFolder(tree, absent)
    tree.list.expand(drive)
    requireSentence(ref host, tree, drive)
    tree.list.setFocus()
    tree.list.setFocusedIndex(rowOf(tree, unwrap drive.lines[0]))
    host.keyPress(.Return)
    requireSentence(ref host, tree, drive)
    Swag.require(tree.list.focusedLine() == drive.lines[0])
    createFolders(absent, ["Returned"])
    host.keyPress(.Return)
    let returned = Path.combine(absent, "Returned")
    waitFolder(ref host, tree, returned)
    Swag.require(drive.lines.count == 1 and
                 tree.list.focusedLine() == drive and
                 tree.list.selectedLine() == selected)

    // A folder that can no longer be read where it stands: a file takes the place of the drive.
    expect Directory.delete(absent, recurse: true)
    expect File.writeAllText(absent, "Not a folder")
    requireSentence(ref host, tree, drive)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    requireSentence(ref host, tree, drive)
    Swag.require(Utf8.contains(treeText(tree), "Réessayer"))

    // So does the mouse.
    expect File.delete(absent)
    createFolders(absent, ["Again"])
    host.click(rowPoint(ref host, tree, unwrap drive.lines[0]))
    let again = Path.combine(absent, "Again")
    Swag.require(tree.list.selectedLine() == selected)
    waitFolder(ref host, tree, again)
    Swag.require(tree.entries.count == tree.list.lineCount())
}

// A drive that does not answer holds back only itself, and a hidden tree asks nothing.
#test
{
    let root = Testing.tempFilePath("scope-tree-stuck-", "")
    createFolders(root, ["Disk/Work", "Stuck/Work"])
    defer catch Directory.delete(root, recurse: true)
    let disk  = Path.combine(root, "Disk")
    let stuck = Path.combine(root, "Stuck")

    // Declared before the host, whose end waits for the blocked worker.
    var gate: Swag.AtomicValue!{u32}
    var wait: Swag.Task
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    defer gate.store(1)
    let window = workspace.primary
    setTreeDrives(window, root, [disk, stuck])
    let tree = openTree(ref host, window, Path.combine(disk, "Work"))
    tree.list.expand(unwrap treeFolder(tree, stuck))
    let work = Path.combine(stuck, "Work")
    waitFolder(ref host, tree, work)

    for item in tree.disks where Path.equals(item!.root, stuck)
    {
        let opened = ref gate
        wait.submit(func|opened|()
        {
            while not opened.load()
            {
                Threading.Thread.sleep(1_ms)
            }
        },
                    executor: ref item.executor)
    }

    var added    = Path.combine(disk, "Added")
    let heldBack = Path.combine(stuck, "Added")
    expect Directory.create(added)
    expect Directory.create(heldBack)
    Threading.waitUntil("a stuck drive holds back the other one", func|host = ref host, tree, ref added|()->bool
    {
        if treeFolder(tree, added)
        {
            return true
        }

        host.fireTimer(tree.timer)
        return false
    })

    Swag.require(not treeFolder(tree, heldBack))
    gate.store(1)
    waitFolder(ref host, tree, heldBack)

    // What changed while the tree was hidden shows with it.
    let treeWindow = unwrap workspace.folderTreeWindow()
    treeWindow.hide()
    host.fireTimer(tree.timer)
    Swag.require(not tree.timer)
    let missed = Path.combine(disk, "Late")
    expect Directory.create(missed)
    treeWindow.show()
    tree.revealWhenVisible()
    Swag.require(tree.timer != null)
    waitFolder(ref host, tree, missed)
}

// The branches beyond the limit of the watches are still followed, at a slower pace.
#test
{
    let root = Testing.tempFilePath("scope-tree-limit-", "")
    createFolders(root, ["One/Inside", "Two/Inside", "Three/Inside"])
    defer catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    window.openExplorer(root)
    completeExplorer(ref host, unwrap window.explorer)
    Swag.require(window.runCommand(ViewerCommands.TreeMode))
    let tree = unwrap window.explorer.folderTree
    tree.watchLimit = 2
    tree.pace       = {listing: 20, drives: 20, retry: 200}
    completeFolderSelection(ref host, tree, root)
    tree.list.expand(unwrap treeFolder(tree, root))
    let names = ["One", "Two", "Three"]
    for name in names
    {
        let path   = Path.combine(root, name)
        let inside = Path.combine(path, "Inside")
        waitFolder(ref host, tree, path)
        tree.list.expand(unwrap treeFolder(tree, path))
        waitFolder(ref host, tree, inside)
    }

    let disk = unwrap tree.disks[0]
    Swag.require(disk.open.count == 4 and disk.watchCount == 2)
    for name in names
    {
        let added = Path.combine(root, name, "Added")
        expect Directory.create(added)
        waitFolder(ref host, tree, added)
    }
}

func pressKeys(host: *Testing.HeadlessHost, keys: [..] const Input.Key)
{
    for key in keys
    {
        host.keyPress(key)
    }
}

// The keyboard walks the tree without opening anything, and Return opens the row it reached.
#test
{
    let root = Testing.tempFilePath("scope-tree-keyboard-", "")
    createFolders(root, ["Images/Holidays/Beach", "Library/Projects", "Library/Zoo", "Papers"])
    defer catch Directory.delete(root, recurse: true)
    let images   = Path.combine(root, "Images")
    let library  = Path.combine(root, "Library")
    let projects = Path.combine(library, "Projects")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    window.togglePinnedFolder(library)
    let tree       = openTree(ref host, window, projects)
    let list       = tree.list
    let explorer   = unwrap window.explorer
    let selected   = list.selectedLine()
    let visits     = explorer.history.entries.count
    let treeWindow = unwrap workspace.folderTreeWindow()
    waitFolder(ref host, tree, images)
    list.setFocus()

    func requireAt(tree: *ExplorerFolderTree, path: string)
    {
        Swag.require(tree.list.focusedLine() == treeFolder(tree, path), Format.toString("The keyboard is not on %\n%", path, treeText(tree)))
    }

    // Left goes up to the drive, then folds it; neither goes further.
    host.keyPress(.Left)
    requireAt(tree, library)
    pressKeys(ref host, [.Left, .Left])
    requireAt(tree, root)
    Swag.require(not treeFolder(tree, library)!.expanded and treeFolder(tree, root)!.expanded)
    Swag.require(list.selectedLine() == treeFolder(tree, library))
    pressKeys(ref host, [.Left, .Left])
    requireAt(tree, root)
    Swag.require(not treeFolder(tree, root)!.expanded and list.selectedLine() == treeFolder(tree, root))

    // Opening the branches again shows the current folder where it stands.
    pressKeys(ref host, [.Right])
    waitFolder(ref host, tree, images)
    list.expand(unwrap treeFolder(tree, library))
    completeFolderSelection(ref host, tree, projects)
    requireAt(tree, root)
    Swag.require(list.selectedLine() == selected)

    // A shortcut has nothing to fold and no row above it.
    let shortcut = treeShortcut(tree, library)
    host.keyPress(.Up)
    Swag.require(list.focusedLine() == shortcut)
    pressKeys(ref host, [.Left, .Right])
    Swag.require(list.focusedLine() == shortcut and not shortcut.expanded and shortcut.lines.isEmpty())

    // Typing finds a folder, though I alone shows the information elsewhere.
    host.keyPress(.I)
    host.sendRune(.I, 'i'_rune)
    requireAt(tree, images)
    Swag.require(not window.infoSheet.isLocallyVisible() and not treeWindow.infoSheet.isLocallyVisible())

    // Right opens a branch read on demand, then enters it.
    host.keyPress(.Right)
    let holidays = Path.combine(images, "Holidays")
    waitFolder(ref host, tree, holidays)
    requireAt(tree, images)
    host.keyPress(.Right)
    requireAt(tree, holidays)

    // A branch that changes elsewhere leaves the keyboard where it is.
    let added = Path.combine(root, "Added")
    expect Directory.create(added)
    waitFolder(ref host, tree, added)
    requireAt(tree, holidays)

    // Nothing was opened until now, and leaving the tree changes nothing either.
    Swag.require(list.selectedLine() == selected and explorer.history.entries.count == visits)
    Swag.require(Path.equals(explorer.requested, projects))
    explorer.focusContent()
    host.pump()
    Swag.require(list.selectedLine() == selected)
    list.setFocus()
    host.keyPress(.Return)
    completeExplorer(ref host, explorer)
    completeFolderSelection(ref host, tree, holidays)
    Swag.require(Path.equals(explorer.requested, holidays) and explorer.history.entries.count == visits + 1)
    requireAt(tree, holidays)

    // The other shortcuts still reach the window.
    treeWindow.explorer!.address.edit.hide()
    host.shortcut(.L, .Control)
    Swag.require(treeWindow.explorer.address.edit.isLocallyVisible())
}

// A key pressed while the way to the current folder is being read keeps the keyboard.
#test
{
    let root = Testing.tempFilePath("scope-tree-focus-", "")
    createFolders(root, ["Library/Projects/Reports/April", "Music"])
    defer catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    let music = Path.combine(root, "Music")
    let tree  = openTree(ref host, window, music)
    let april = Path.combine(root, "Library", "Projects", "Reports", "April")
    tree.list.setFocus()
    window.explorer!.navigate(april)
    host.keyPress(.Home)
    let focused = tree.list.focusedLine()
    Swag.require(focused == treeFolder(tree, root) and not treeFolder(tree, april))
    completeFolderSelection(ref host, tree, april)
    Swag.require(tree.list.focusedLine() == focused)
}

// A double click opens a folder once and folds it. The middle button opens it in a tab, as in a
// listing.
#test
{
    let root = Testing.tempFilePath("scope-tree-clicks-", "")
    createFolders(root, ["Disk/Library/Projects", "Disk/Papers"])
    defer catch Directory.delete(root, recurse: true)
    let disk    = Path.combine(root, "Disk")
    let absent  = Path.combine(root, "Absent")
    let library = Path.combine(disk, "Library")
    let papers  = Path.combine(disk, "Papers")
    let project = Path.combine(library, "Projects")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [disk, absent])
    window.togglePinnedFolder(library)
    let tree     = openTree(ref host, window, papers)
    let explorer = unwrap window.explorer

    func doubleClickAt(host: *Testing.HeadlessHost, explorer: *Explorer, point: Math.Point)
    {
        host.click(point)
        completeExplorer(host, explorer)
        host.doubleClick(point)
        host.mouseUp(point)
        completeExplorer(host, explorer)
    }

    var visits = explorer.history.entries.count
    let line   = unwrap treeFolder(tree, library)
    doubleClickAt(ref host, explorer, rowPoint(ref host, tree, line))
    waitFolder(ref host, tree, project)
    visits += 1
    Swag.require(line.expanded and
                 Path.equals(explorer.requested, library) and
                 explorer.history.entries.count == visits)
    completeFolderSelection(ref host, tree, library)
    doubleClickAt(ref host, explorer, rowPoint(ref host, tree, line))
    Swag.require(not line.expanded and explorer.history.entries.count == visits)
    completeFolderSelection(ref host, tree, library)

    // The mark folds alone: a double click there folds and unfolds.
    let row     = rowOf(tree, line)
    let text    = tree.list.cellTextRect(row, 0)
    let metrics = tree.themeMetrics()
    let mark    = text.x - tree.list.iconSize - metrics.iconText_Margin - metrics.list_ExpandSize * 0.5
    var point   = tree.list.listView.localToSurface(Math.Point{mark, text.vertCenter()})
    host.surface.surfaceToScreen(ref point)
    host.click(point)
    Swag.require(line.expanded)
    host.doubleClick(point)
    host.mouseUp(point)
    Swag.require(not line.expanded and explorer.history.entries.count == visits)

    // A shortcut and the row of a drive that can't be read act once.
    host.click(rowPoint(ref host, tree, unwrap treeFolder(tree, papers)))
    completeExplorer(ref host, explorer)
    completeFolderSelection(ref host, tree, papers)
    let shortcut = treeShortcut(tree, library)
    visits = explorer.history.entries.count + 1
    doubleClickAt(ref host, explorer, rowPoint(ref host, tree, shortcut))
    completeFolderSelection(ref host, tree, library)
    Swag.require(explorer.history.entries.count == visits and not line.expanded and not shortcut.expanded)

    let drive = unwrap treeFolder(tree, absent)
    tree.list.expand(drive)
    followTree(ref host, tree, func|drive|()->bool => drive.lines.count == 1, "The drive does not say that it can't be read")
    doubleClickAt(ref host, explorer, rowPoint(ref host, tree, unwrap drive.lines[0]))
    Swag.require(drive.expanded and explorer.history.entries.count == visits)
    Swag.require(tree.list.selectedLine() == treeFolder(tree, library))

    // The middle button: not on a heading, then on a shortcut and on a folder.
    host.click(treeRowPoint(ref host, tree, appStrings().home_Drives), .Middle)
    Swag.require(workspace.scenes.count == 1 and tree.isVisible())
    host.click(rowPoint(ref host, tree, shortcut), .Middle)
    Swag.require(workspace.scenes.count == 2)
    let first = unwrap workspace.scenes[1]!.views[0].document
    completeQueuedViewerFile(ref host, first)
    Swag.require(first.isExploring() and Path.equals(first.explorer!.requested, library))
    workspace.selectScene(0)
    host.pump()

    let again = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
    again.pace = {listing: 20, drives: 20}
    waitFolder(ref host, again, papers)
    let visited = String.from(workspace.scenes[0]!.views[0].document!.explorer!.requested)
    host.click(rowPoint(ref host, again, unwrap treeFolder(again, papers)), .Middle)
    Swag.require(workspace.scenes.count == 3)
    let second = unwrap workspace.scenes[2]!.views[0].document
    completeQueuedViewerFile(ref host, second)
    Swag.require(second.isExploring() and Path.equals(second.explorer!.requested, papers))
    workspace.selectScene(0)
    Swag.require(Path.equals(workspace.scenes[0]!.views[0].document!.explorer!.requested, visited))
}

// Shows the row of the folder, as only the folders on screen are looked into, and waits for its mark.
internal func waitMark(host: *Testing.HeadlessHost, tree: *ExplorerFolderTree, path: string, shown: bool)
{
    tree.list.ensureVisibleLine(rowOf(tree, unwrap treeFolder(tree, path)))
    followTree(host,
               tree,
               func|tree, path, shown|()->bool
               {
                   let line = treeFolder(tree, path)
                   return line != null and line.canExpand() == shown
               },
               Format.toString("The mark of % is not right", path))
}

// Only a folder with something to show offers to unfold, and the mark follows what happens there.
#test
{
    for wholeDrive in [false, true]
    {
        let root = Testing.tempFilePath("scope-tree-marks-", "")
        createFolders(root, ["Disk/Empty", "Disk/Files", "Disk/Full/Inside", "Disk/Secret/.hidden", "Disk/Way/.store/Inner", "Other/Closed"])
        defer catch Directory.delete(root, recurse: true)
        let disk   = Path.combine(root, "Disk")
        let other  = Path.combine(root, "Other")
        let empty  = Path.combine(disk, "Empty")
        let files  = Path.combine(disk, "Files")
        let full   = Path.combine(disk, "Full")
        let secret = Path.combine(disk, "Secret")
        let way    = Path.combine(disk, "Way")
        expect File.writeAllText(Path.combine(files, "Notes.txt"), "Scope")
        for i in 40
        {
            expect Directory.create(Path.combine(disk, Format.toString("Leaf %", i)))
        }

        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host, height: 420)
        defer host.shutdown()
        let window = workspace.primary
        window.showHiddenItems = false
        setTreeDrives(window, root, [disk, other])
        window.openExplorer(Path.combine(way, ".store"))
        completeExplorer(ref host, unwrap window.explorer)
        Swag.require(window.runCommand(ViewerCommands.TreeMode))
        let tree = unwrap window.explorer.folderTree
        tree.watchWholeDrives = wholeDrive
        window.explorer.setTreeFiles(.Hidden)

        // The rare second look leaves the reports of a drive alone to tell what changed.
        tree.pace = {listing: 20, drives: 20, probe: wholeDrive ? 600_000_u64 : 20_u64}
        completeFolderSelection(ref host, tree, Path.combine(way, ".store"))
        Swag.require(treeFolder(tree, way)!.canExpand())

        // The rows beyond the view wait until they are shown.
        let middle = Path.combine(disk, "Leaf 18")
        let far    = unwrap treeFolder(tree, middle)
        for path in [empty.toString(), files.toString(), secret.toString()]
        {
            waitMark(ref host, tree, path, false)
        }

        let label = tree.list.cellTextRect(rowOf(tree, unwrap treeFolder(tree, empty)), 0).x
        Swag.require(label == tree.list.cellTextRect(rowOf(tree, unwrap treeFolder(tree, full)), 0).x)
        Swag.require(treeFolder(tree, full)!.canExpand())
        Swag.require(far.canExpand() and tree.entries[far.index].probeAt == 0)
        host.fireTimer(tree.probeTimer)
        completeTreeWork(ref host, tree)
        Swag.require(not tree.probeTimer)
        tree.list.ensureVisibleLine(rowOf(tree, far))
        Swag.require(tree.probeTimer != null)
        host.fireTimer(tree.probeTimer)
        Swag.require(tree.probeTimer == null and tree.entries[far.index].probeAt != 0)
        waitMark(ref host, tree, middle, false)

        // A closed drive is never looked into.
        let closed = unwrap treeFolder(tree, other)
        Swag.require(closed.canExpand() and tree.entries[closed.index].probeAt == 0)

        // The mark comes back with a first subfolder, and leaves with the last one.
        expect Directory.create(Path.combine(empty, "First"))
        waitMark(ref host, tree, empty, true)
        expect Directory.delete(Path.combine(full, "Inside"))
        waitMark(ref host, tree, full, false)

        // An open branch that empties too, and it opens again by itself.
        tree.list.expand(unwrap treeFolder(tree, empty))
        waitFolder(ref host, tree, Path.combine(empty, "First"))
        expect Directory.delete(Path.combine(empty, "First"))
        waitMark(ref host, tree, empty, false)
        expect Directory.create(Path.combine(empty, "Second"))
        waitMark(ref host, tree, empty, true)

        // A folder that can't be read leaves the question open.
        Swag.require(ExplorerFolderDisk.glance(Path.combine(disk, "Nowhere"), true) == .Unreadable)

        // Another choice of hidden items looks at once, and so does Refresh.
        tree.pace.probe        = 600_000
        window.showHiddenItems = true
        window.explorer.refreshHiddenItems()
        waitMark(ref host, tree, secret, true)
        expect Directory.create(Path.combine(files, "New"))
        host.pump()
        Swag.require(window.runCommand(ViewerCommands.Refresh))
        waitMark(ref host, tree, files, true)

        // A new current folder opens the way to it, below a folder that had no mark.
        let leaf   = Path.combine(disk, "Leaf 0")
        let inside = Path.combine(leaf, "Inside")
        waitMark(ref host, tree, leaf, false)
        expect Directory.create(inside)
        window.openExplorer(inside)
        completeExplorer(ref host, window.explorer)
        completeFolderSelection(ref host, tree, inside)
    }
}

// The menu of the tree closes the branches and reads them again, by commands every client has.
#test
{
    let root = Testing.tempFilePath("scope-tree-menu-", "")
    createFolders(root, ["Library/Projects/Reports", "Music/Live"])
    defer catch Directory.delete(root, recurse: true)
    let library = Path.combine(root, "Library")
    let reports = Path.combine(library, "Projects", "Reports")
    let music   = Path.combine(root, "Music")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    window.openExplorer(reports)
    completeExplorer(ref host, unwrap window.explorer)
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.CollapseAll).hidden)
    let tree     = openTree(ref host, window, reports)
    let explorer = window.explorer
    let visits   = explorer.history.entries.count
    tree.list.expand(unwrap treeFolder(tree, music))
    waitFolder(ref host, tree, Path.combine(music, "Live"))

    // The listing is active, and the command still reaches the tree beside it.
    let commands = expect window.lens.listMcpCommands(#raw """{"query":"scope.explore.folderTree.collapseAll"}""")
    Swag.require(Utf8.contains(commands, ViewerCommands.CollapseAll) and Utf8.contains(commands, appStrings().help_CollapseAll))
    let pending = expect window.lens.runMcpCommand(#raw """{"name":"scope.explore.folderTree.collapseAll"}""")
    Swag.require(Utf8.contains(pending, "queued"))
    host.pumpPostedEvents()
    let drive = unwrap treeFolder(tree, root)
    Swag.require(not drive.expanded and tree.list.selectedLine() == drive and not treeFolder(tree, library))
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.CollapseAll).disabled)
    followTree(ref host, tree, func|tree|()->bool => not tree.disks[0]!.isWatching(), "The closed branches are still watched")
    Swag.require(not drive.expanded and
                 Path.equals(explorer.requested, reports) and
                 explorer.history.entries.count == visits)

    // The branches below were closed too.
    tree.list.expand(drive)
    waitFolder(ref host, tree, music)
    Swag.require(not treeFolder(tree, music)!.expanded and not treeFolder(tree, library)!.expanded)
    Swag.require(tree.list.selectedLine() == treeFolder(tree, library))

    // Right click: a folder, then a heading and the empty room below the rows.
    host.clickPopupMenuItemWhenShown(ViewerCommands.CollapseAll)
    host.click(rowPoint(ref host, tree, unwrap treeFolder(tree, music)), .Right)
    Swag.require(host.autoHandled and not drive.expanded)

    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    var empty = tree.list.listView.localToSurface(Math.Point{20, tree.list.listView.clientRect().height - 4})
    host.surface.surfaceToScreen(ref empty)
    var names: Array!{String}
    host.app.sigFrame += func|host = ref host, ref names|(_)
    {
        if let menu = host.capturedPopupMenu() where names.isEmpty()
        {
            for item in menu.items
            {
                names.add(item!.name.text)
            }
        }
    }

    for point in [treeRowPoint(ref host, tree, appStrings().home_Drives), empty]
    {
        names.clear()

        // The refresh of the menu reaches the tree, not the listing.
        for row in tree.list.lineCount()
        {
            tree.entries[tree.list.lineAt(cast(u32, row))!.index].probeAt = 1
        }

        host.clickPopupMenuItemWhenShown(ViewerCommands.Refresh)
        host.click(deref point, .Right)
        Swag.require(host.autoHandled and names.count == 2)
        Swag.require(names[0] == "Tout replier" and names[1] == "Actualiser")
        Swag.require(tree.entries[treeFolder(tree, root)!.index].probeAt == 0)
    }

    completeTreeWork(ref host, tree)
}

func completeTreeWork(host: *Testing.HeadlessHost, tree: *ExplorerFolderTree)
{
    followTree(host, tree, func()->bool => true, "The tree is still at work")
}

func treeSession(workspace: *ViewerWorkspace)->Array!{String}
{
    for ref scene in workspace.restored
    {
        for ref view in scene.views where view.treeMode
        {
            return view.openFolders
        }
    }

    return {}
}

// The open branches come back with the session, without waking what is gone or closing what the
// reader opens or opening what the reader closed.
#test
{
    let root = Testing.tempFilePath("scope-tree-branches-", "")
    createFolders(root, ["Disk/Library/Projects/Reports", "Disk/Music/Live/Year", "Disk/Gone/Below/Deep", "Disk/Vault/Kept/Inside",
                         "Disk/Archive/Old/Older", "Key/Photos/Summer", "Net/Share/Team"])
    defer catch Directory.delete(root, recurse: true)
    let disk     = Path.combine(root, "Disk")
    let key      = Path.combine(root, "Key")
    let net      = Path.combine(root, "Net")
    let reports  = Path.combine(disk, "Library", "Projects", "Reports")
    let live     = Path.combine(disk, "Music", "Live")
    let archive  = Path.combine(disk, "Archive")
    let vault    = Path.combine(disk, "Vault")
    let photos   = Path.combine(key, "Photos")
    let share    = Path.combine(net, "Share")
    let settings = Testing.tempFilePath("scope-tree-branches-", ".scc")
    defer catch File.delete(settings)
    for i in 40
    {
        expect Directory.create(Path.combine(disk, "Archive", Format.toString("Volume %", i)))
    }

    scope
    {
        var publisher: File.MountPrivacyPublisher
        expect publisher.open(vault, true)
        defer publisher.close()
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host)
        defer host.shutdown()
        host.app.setStatePath(settings)
        let window = workspace.primary
        setTreeDrives(window, root, [disk, key, net])
        let tree = openTree(ref host, window, reports)
        for path in [Path.combine(disk, "Music"), live, Path.combine(disk, "Gone"), Path.combine(disk, "Gone", "Below"), vault,
                     Path.combine(vault, "Kept"), archive, Path.combine(archive, "Old"), key, photos, net, share]
        {
            waitFolder(ref host, tree, deref path)
            tree.list.expand(unwrap treeFolder(tree, deref path))
            completeTreeWork(ref host, tree)
        }

        waitFolder(ref host, tree, Path.combine(share, "Team"))
        workspace.destroy()
        host.pump()
    }

    // Between the two sessions a folder is deleted, a drive unplugged, and another stops answering.
    expect Directory.delete(Path.combine(disk, "Gone"), recurse: true)
    expect Directory.delete(net, recurse: true)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, height: 420)
    defer host.shutdown()
    setTreeDrives(workspace.primary, root, [disk, net])
    host.app.setStatePath(settings)
    expect host.app.loadState()
    let saved = treeSession(workspace)
    Swag.require(saved.contains(live) and saved.contains(photos) and saved.contains(share))
    for path in saved
    {
        Swag.require(not Utf8.contains(path.toSlice(), "Vault"), deref path)
    }

    workspace.scanSavedScenes()
    workspace.restoreScenes()
    let window = workspace.activeDocument()
    let tree   = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
    tree.pace = {listing: 20, drives: 20}

    // Nothing shows until every branch is open and the current folder is selected.
    Swag.require(tree.arriving and tree.list.presentationOpacity == 0)
    Threading.waitUntil("The tree did not appear", func|ref host, tree|()->bool
    {
        host.pump()
        return not tree.arriving
    })
    let arrived = tree.list.selectedLine()
    Swag.require(arrived != null and arrived == treeFolder(tree, reports))
    Swag.require(treeFolder(tree, Path.combine(live, "Year")) != null)
    Swag.require(treeFolder(tree, Path.combine(archive, "Old", "Older")) != null)
    host.finishAnimations()
    Swag.require(tree.list.presentationOpacity == 1)

    completeExplorer(ref host, unwrap window.explorer)
    completeFolderSelection(ref host, tree, reports)
    Swag.require(not treeFolder(tree, vault)!.expanded and not treeFolder(tree, Path.combine(disk, "Gone")))

    // The long branch above the current folder did not push it out of view.
    let selected = rowOf(tree, unwrap tree.list.selectedLine())
    Swag.require(tree.list.firstVisibleLineIndex() <= selected and selected <= tree.list.lastVisibleLineIndex())

    // The silent drive stays closed, without a complaint and without another try.
    let drive = unwrap treeFolder(tree, net)
    Swag.require(not drive.expanded and drive.lines.isEmpty() and drive.canExpand())
    createFolders(net, ["Share/Team"])
    for _ in 5
    {
        host.fireTimer(tree.timer)
        completeTreeWork(ref host, tree)
    }

    Swag.require(not drive.expanded and tree.openFolders().contains(share) and tree.openFolders().contains(photos))

    // It opens as it was once the reader asks, and so does the drive plugged in again.
    tree.list.expand(drive)
    waitFolder(ref host, tree, Path.combine(share, "Team"))
    setTreeDrives(workspace.primary, root, [disk, key, net])
    waitFolder(ref host, tree, Path.combine(photos, "Summer"))

    // What the reader closes stays closed.
    tree.list.collapse(unwrap treeFolder(tree, archive))
    completeTreeWork(ref host, tree)
    Swag.require(not treeFolder(tree, archive)!.expanded and not tree.openFolders().contains(archive))
}

// A drive that is slow to answer does not hide the tree for long.
#test
{
    let root = Testing.tempFilePath("scope-tree-arrival-", "")
    createFolders(root, ["Library"])
    defer catch Directory.delete(root, recurse: true)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    window.openExplorer(root)
    completeExplorer(ref host, unwrap window.explorer)
    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    let tree = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
    Swag.require(tree.arriving and tree.arrivalTimer != null)
    host.fireTimer(tree.arrivalTimer)
    host.finishAnimations()
    Swag.require(not tree.arriving and tree.arrivalTimer == null and tree.list.presentationOpacity == 1)
    completeTreeWork(ref host, tree)
}

struct OlderSceneView
{
    cellPlusOne: u64
    path:        String
    places:      bool
    leftPane:    bool
    treeMode:    bool
}

struct OlderScene
{
    views:  Array!{OlderSceneView}
    layout: SceneLayout
    active: u64
    linked: bool
}

// A session written before the branches were kept opens its tree all the same.
#test
{
    let root = Testing.tempFilePath("scope-tree-older-", "")
    createFolders(root, ["Work"])
    defer catch Directory.delete(root, recurse: true)
    var older:      Array!{OlderScene}
    with var scene: OlderScene
    {
        .layout = .SideBySide
        .linked = true
        .views.add({cellPlusOne: 1, places: true, leftPane: true, treeMode: true})
        .views.add({cellPlusOne: 2, places: true})
    }

    older.add(scene)

    var fields: Serialization.Value
    var writer: Serialization.Serializer
    expect writer.startNamed(ref fields, true)
    expect writer.beginSection(.Unordered)
    expect writer.serialize("Scope.Scenes", ref older)
    expect writer.endSection()
    expect writer.end()

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    setTreeDrives(workspace.primary, root, [root])
    var reader: Serialization.Serializer
    expect reader.startNamed(ref fields, false)
    expect reader.beginSection(.Unordered)
    workspace.serializeScenes(ref reader)
    expect reader.endSection()
    expect reader.end()
    workspace.restoreScenes()
    let tree = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
    waitFolder(ref host, tree, root)
    Swag.require(tree.openFolders().isEmpty() and not treeFolder(tree, root)!.expanded)
}

// A heading folds its section, whose rows wait with their branches and the selection. Opening a
// folder leaves the section folded, and the next session finds it as it was.
#test
{
    let root = Testing.tempFilePath("scope-tree-sections-", "")
    createFolders(root, ["Library/Projects", "Music"])
    defer catch Directory.delete(root, recurse: true)
    let library  = Path.combine(root, "Library")
    let projects = Path.combine(library, "Projects")
    let music    = Path.combine(root, "Music")
    let settings = Testing.tempFilePath("scope-tree-sections-", ".scc")
    defer catch File.delete(settings)

    scope
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host)
        defer host.shutdown()
        host.app.setStatePath(settings)
        let window = workspace.primary
        setTreeDrives(window, root, [root])
        window.togglePinnedFolder(library)
        let tree = openTree(ref host, window, projects)
        let list = tree.list
        waitFolder(ref host, tree, music)
        Swag.require(list.lineHeight() >= 24 and list.lineHeight() <= 26)
        Swag.require(window.explorer!.list.lineHeight() >= tree.themeMetrics().list_LineHeight)

        let branch  = treeFolder(tree, library)
        let heading = unwrap list.lineAt(treeRow(tree, appStrings().home_Drives))
        host.click(rowPoint(ref host, tree, heading))
        Swag.require(heading.sectionFold == .Folded and not treeFolder(tree, root) and not list.selectedLine())
        Swag.require(treeShortcut(tree, library) != null)
        window.explorer.navigate(music)
        completeExplorer(ref host, window.explorer)
        completeTreeWork(ref host, tree)
        Swag.require(heading.sectionFold == .Folded and not treeFolder(tree, root))

        // The branches come back as they were, on the folder opened meanwhile.
        discard expect window.lens.runMcpCommand(#raw """{"name":"scope.explore.folderTree.toggleSection","arguments":{"section":"Drives"}}""")
        host.pumpPostedEvents()
        completeFolderSelection(ref host, tree, music)
        Swag.require(treeFolder(tree, library) == branch and branch!.expanded)
        host.click(treeRowPoint(ref host, tree, appStrings().home_Pinned))
        Swag.require(list.lineAt(1)!.itemAt(0).name.text == appStrings().home_Drives)
        workspace.destroy()
        host.pump()
    }

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    host.app.setStatePath(settings)
    expect host.app.loadState()
    Swag.require(workspace.primary.foldedPlaces.count == 1 and workspace.primary.foldedPlaces[0] == .Pinned)
}

// Pins move with the mouse and by command. The view, the selection and the branches stay, and two
// folders of one name show where they are.
#test
{
    let root = Testing.tempFilePath("scope-tree-pins-", "")
    createFolders(root, ["Work/Shared/Photos", "Home/Shared/Photos", "Music"])
    defer catch Directory.delete(root, recurse: true)
    let work  = Path.combine(root, "Work", "Shared", "Photos")
    let home  = Path.combine(root, "Home", "Shared", "Photos")
    let music = Path.combine(root, "Music")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    for path in [home, work, music]
    {
        window.togglePinnedFolder(deref path)
    }

    let tree     = openTree(ref host, window, root)
    let explorer = unwrap window.explorer
    let visits   = explorer.history.entries.count
    let selected = tree.list.selectedLine()
    completeTreeWork(ref host, tree)
    Swag.require(treeShortcut(tree, work).itemAt(0).name.text == "Photos  Work" and treeShortcut(tree, home).itemAt(0).name.text == "Photos  Home")
    Swag.require(treeShortcut(tree, music).itemAt(0).name.text == "Music")

    func requireOrder(window: *ViewerWindow, tree: *ExplorerFolderTree, paths: [..] const String)
    {
        for path, index in paths
        {
            Swag.require(Path.equals(window.pinnedFolders[index], deref path), treeText(tree))
            Swag.require(tree.list.lineAt(cast(u32, index + 1)) == treeShortcut(tree, deref path), treeText(tree))
        }
    }

    // Escape and a drop outside the section leave the order alone; the last gap ends the section.
    requireOrder(window, tree, [music, work, home])
    let top   = rowPoint(ref host, tree, treeShortcut(tree, music))
    var under = rowPoint(ref host, tree, treeShortcut(tree, home))
    under.y += tree.list.lineHeight() * 0.4
    host.mouseDown(top)
    host.moveMouse(under)
    Swag.require(tree.list.dropMark == .After and tree.list.dropMarkIndex == 3)
    host.keyPress(.Escape)
    Swag.require(tree.list.dropMark == .None)
    host.mouseUp(under)
    host.drag(top, rowPoint(ref host, tree, unwrap treeFolder(tree, root)))
    requireOrder(window, tree, [music, work, home])
    host.drag(top, under)
    requireOrder(window, tree, [work, home, music])
    Swag.require(tree.list.dropMark == .None)

    // The menu of a pin and the commands.
    host.clickPopupMenuItemWhenShown(ViewerCommands.MovePinUp)
    host.click(rowPoint(ref host, tree, treeShortcut(tree, music)), .Right)
    Swag.require(host.autoHandled)
    requireOrder(window, tree, [work, music, home])
    var path = String.from(work)
    path.replace("\\", "/")
    discard expect window.lens.runMcpCommand(Format.toString(#raw """{"name":"scope.explore.pinFolder.moveDown","arguments":{"path":"%"}}""", path))
    host.pumpPostedEvents()
    requireOrder(window, tree, [music, work, home])
    discard expect window.lens.runMcpCommand(Format.toString(#raw """{"name":"scope.explore.pinFolder.moveTo","arguments":{"path":"%","position":3}}""", path))
    host.pumpPostedEvents()
    requireOrder(window, tree, [music, home, work])
    Swag.require(tree.list.selectedLine() == selected and
                 explorer.history.entries.count == visits and
                 tree.list.scrollWnd.scrollPosition().y == 0)

    // A press that does not move still opens.
    host.click(rowPoint(ref host, tree, treeShortcut(tree, music)))
    completeExplorer(ref host, explorer)
    Swag.require(Path.equals(explorer.requested, music))
}

// A drive shows the name it was given once it answers, and its free space under the pointer. One that
// does not answer keeps its plain name and holds back no other.
#test
{
    let root = Testing.tempFilePath("scope-tree-names-", "")
    createFolders(root, ["Disk/Work", "Key"])
    defer catch Directory.delete(root, recurse: true)
    let disk   = Path.combine(root, "Disk")
    let key    = Path.combine(root, "Key")
    let absent = Path.combine(root, "Absent")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [Format.toString("%\tSystem", disk), key, absent])
    let tree = openTree(ref host, window, Path.combine(disk, "Work"))
    completeTreeWork(ref host, tree)
    Swag.require(treeFolder(tree, disk)!.itemAt(0).name.text == "System (Disk)", treeText(tree))
    Swag.require(treeFolder(tree, key)!.itemAt(0).name.text == "Key" and treeFolder(tree, absent)!.itemAt(0).name.text == "Absent")

    host.moveMouse(rowPoint(ref host, tree, unwrap treeFolder(tree, key)))
    let space = expect Directory.volumeSpace(key)
    let tip   = tree.hoverText()
    Swag.require(Utf8.contains(tip.toSlice(), displaySize(space.capacity).toSlice()), tip)
    host.moveMouse(rowPoint(ref host, tree, unwrap treeFolder(tree, absent)))
    completeTreeWork(ref host, tree)
    Swag.require(tree.hoverText().isEmpty())

    // A new name shows the next time the drive is asked.
    setTreeDrives(window, root, [disk, Format.toString("%\tTravel", key), absent])
    tree.refresh()
    completeTreeWork(ref host, tree)
    Swag.require(treeFolder(tree, key)!.itemAt(0).name.text == "Travel (Key)" and treeFolder(tree, disk)!.itemAt(0).name.text == "Disk")
}

// Starting inside a drive mounted below another one opens nothing in the outer drive.
#test
{
    let root = Testing.tempFilePath("scope-tree-start-", "")
    createFolders(root, ["Work"])
    defer catch Directory.delete(root, recurse: true)
    let outer = String.from(unwrap Path.rootName(expect Path.absolute(root)))
    let work  = Path.combine(root, "Work")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    setTreeDrives(workspace.primary, root, [outer, root])
    let tree = openTree(ref host, workspace.primary, work)
    Swag.require(not treeFolder(tree, outer)!.expanded and treeFolder(tree, root)!.expanded, Format.toString("outer expanded % root expanded % pending %", treeFolder(tree, outer)!.expanded, treeFolder(tree, root)!.expanded, tree.hasPendingWork()))
}

// The tree lists the files of a branch after its folders. A pane listing folders makes it hide them
// again, and a file chosen in the tree opens in the pane that reads.
#test
{
    let root = Testing.tempFilePath("scope-tree-files-", "")
    createFolders(root, ["Disk/Inside"])
    defer catch Directory.delete(root, recurse: true)
    let disk = Path.combine(root, "Disk")
    let file = Path.combine(disk, "Notes.txt")
    expect File.writeAllText(file, "Scope")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, height: 420)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [disk])
    window.openExplorer(disk)
    completeExplorer(ref host, unwrap window.explorer)
    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    let scene    = unwrap workspace.scene()
    let explorer = unwrap workspace.folderTreeWindow()!.explorer
    let tree     = unwrap explorer.folderTree
    completeTreeSelection(ref host, tree, "Disk")

    // A listing follows the tree, which then shows folders only.
    Swag.require(not tree.isShowingFiles() and treeFolder(tree, file) == null)

    // The bottom line says how many folders the tree lists; files are not counted.
    Swag.require(tree.folderCount() == 1 and explorer.footLabel.text() == appStrings().explore_OneFolder)

    explorer.setTreeFiles(.Shown)
    Swag.require(tree.isShowingFiles())
    tree.list.expand(unwrap treeFolder(tree, disk))
    waitFolder(ref host, tree, file)
    Swag.require(tree.folderCount() == 2 and explorer.footLabel.text() == Format.toString(appStrings().explore_FolderCount, 2))
    let inside = Path.combine(disk, "Inside")
    Swag.require(rowOf(tree, unwrap treeFolder(tree, inside)) < rowOf(tree, unwrap treeFolder(tree, file)))
    Swag.require(not treeFolder(tree, file)!.canExpand())

    let listing = unwrap scene.views[scene.viewInCell(1)].document
    host.click(rowPoint(ref host, tree, unwrap treeFolder(tree, file)))
    completeExplorer(ref host, unwrap listing.explorer)
    Swag.require(listing.explorer.selected != Swag.U64.Max)
    Swag.require(Path.equals(listing.explorer.entries[listing.explorer.selected].path, file))
}

// A folder dropped onto a reading pane is listed there, and that pane follows nothing.
#test
{
    let root = Testing.tempFilePath("scope-tree-drag-", "")
    createFolders(root, ["Disk/Inside"])
    defer catch Directory.delete(root, recurse: true)
    let disk   = Path.combine(root, "Disk")
    let inside = Path.combine(disk, "Inside")
    let file   = Path.combine(disk, "Notes.txt")
    expect File.writeAllText(file, "Scope")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, height: 420)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [disk])
    window.openExplorer(disk)
    completeExplorer(ref host, unwrap window.explorer)
    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    let scene = unwrap workspace.scene()
    let tree  = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
    completeTreeSelection(ref host, tree, "Disk")
    tree.list.expand(unwrap treeFolder(tree, disk))
    waitFolder(ref host, tree, inside)

    // The listing opens a file and becomes a reader, which keeps following the tree.
    let index   = scene.viewInCell(1)
    let reader  = unwrap scene.views[index].document
    let listing = unwrap reader.explorer
    for slot in listing.shown where not listing.entries[slot].directory
    {
        listing.activate(slot)
        break
    }

    completeQueuedViewerFile(ref host, reader)
    Swag.require(not reader.isExploring() and scene.sourceOf(index) == scene.folderTreeIndex())

    var target = reader.localToSurface(reader.clientRect().center())
    host.surface.surfaceToScreen(ref target)

    // Starting the drag needs a desktop; the drop it ends with is delivered directly.
    Swag.require(host.dropFiles(target, [inside.toString()]) != .None)
    host.pump()
    completeQueuedViewerFile(ref host, reader)
    Swag.require(reader.isExploring() and scene.sourceOf(index) == scene.folderTreeIndex())
    let target2 = reader.explorer
    completeExplorer(ref host, target2)
    Swag.require(Path.equals(target2.listing.path, inside))
}
