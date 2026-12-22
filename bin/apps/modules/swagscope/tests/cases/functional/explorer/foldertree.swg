#global private

using Core, Gui

internal func completeTreeSelection(host: *Testing.HeadlessHost, tree: *ExplorerFolderTree, name: string)
{
    let deadline = Time.monotonicMilliseconds() + 5_000
    while true
    {
        host.pump()
        let line = tree.list.selectedLine()
        if line and line.itemAt(0).name.text == name and not tree.hasPendingWork()
        {
            return
        }

        Swag.require(Time.monotonicMilliseconds() < deadline, Format.toString("The tree did not reveal %", name))
        Threading.Thread.sleep(1_ms)
    }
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
    window.openExplorer(reports)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Names)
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
    Swag.require(treeExplorer.treeMode and treeWindow.cellCaption.close.isVisible())
    Swag.require(explorer.leftPaneButton.isLocallyVisible() and explorer.leftPaneButton.isChecked)
    Swag.require(explorer.leftPaneButton.position.x == 0 and
                 explorer.leftPaneButton.position.right() <= explorer.upButton.position.x)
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
    host.clickWnd(treeWindow.cellCaption.close)
    Swag.require(workspace.folderTreeWindow() == null and scene.views.count == 1 and scene.layout == .Single)
    Swag.require(workspace.activeDocument() == window and Path.equals(explorer.requested, reports))
    host.clickWnd(explorer.leftPaneButton)
    Swag.require(workspace.folderTreeWindow() and scene.views.count == 2)
    host.clickWnd(explorer.leftPaneButton)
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
    let root      = unwrap Path.rootName(directory)
    let name      = Path.fileName(directory) orelse directory.toString()
    let missing   = Testing.tempFilePath("scope-tree-missing-", "")
    window.home.useDrives = true
    window.togglePinnedFolder(missing)
    window.togglePinnedFolder(directory)
    window.openExplorer(directory)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    let tree = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
    completeTreeSelection(ref host, tree, name)
    let driveHeading = treeRow(tree, appStrings().home_Drives)
    let driveRow     = treeRow(tree, root)
    let drive        = unwrap tree.list.lineAt(driveRow)
    Swag.require(driveHeading < driveRow and not drive.parent and drive.canExpand())
    Swag.require(drive.itemAt(0).icon.index == cast(s32, ViewerIcons.Drive))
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
    let drive  = unwrap Path.rootName(expect Path.absolute(base))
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

    host.clickWnd(explorer.leftPaneButton)
    let tree = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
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
    window.openExplorer(garden)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Names)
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
    Swag.require(explorer.modeChoice == .Names and Path.equals(explorer.requested, garden))
    Swag.require(explorer.shown.count == 1 and explorer.entries[explorer.shown[0]].name == "Plan.txt")
}
