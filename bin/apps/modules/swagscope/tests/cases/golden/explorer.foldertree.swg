#global private

using Core, Gui, Pixel

// Shows a drive under a name of its own: the path of a temporary folder differs at each run.
func nameDrive(tree: *ExplorerFolderTree, path, name: string)
{
    let item = treeFolder(tree, path)!.itemAt(0)
    item.name = name
    tree.list.invalidate()
}

// The tree and a folder listing are separate Explorer cells with one shared divider. The keyboard is on
// another row than the selection, and only the folders that hold folders can unfold.
#[Swag.TestTag("golden")]
#test
{
    let root    = Testing.tempFilePath("scope-tree-ink-", "")
    let library = Path.combine(root, "Library")
    let project = Path.combine(library, "Projects")
    let reports = Path.combine(project, "Reports")
    let media   = Path.combine(library, "Media")
    let papers  = Path.combine(root, "Papers")
    expect Directory.create(reports, recurse: true)
    expect Directory.create(media)
    expect Directory.create(papers)
    expect Directory.create(Path.combine(project, "Notes"))
    defer catch Directory.delete(root, recurse: true)
    expect File.writeAllText(Path.combine(reports, "April.txt"), "April")
    expect File.writeAllText(Path.combine(reports, "May.txt"), "May")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 900, height: 490)
    defer host.shutdown()
    let window = workspace.primary
    setTreeDrives(window, root, [root])
    window.home.useSystemPlaces = true
    for kind in ViewerHomeFolders.SystemPlaceKinds
    {
        window.systemPlaces.add(kind == .UserDocuments ? papers : String{})
    }

    window.rememberExplored(media, listed: true)
    window.openExplorer(reports)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Names)
    explorer.address.breadcrumb.maxVisibleItems = 2
    window.togglePinnedFolder(library)
    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    let tree = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
    completeTreeSelection(ref host, tree, "Reports")
    waitMark(ref host, tree, papers, false)
    waitMark(ref host, tree, media, false)
    waitMark(ref host, tree, Path.combine(project, "Notes"), false)
    waitMark(ref host, tree, reports, false)
    tree.list.scrollWnd.setScrollPos(0, 0)
    tree.list.setFocus()
    host.keyPress(.Up)
    nameDrive(tree, root, "C:/")

    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "explorer.foldertree.encre")
}

// A narrow tab keeps its tree, folder listing and linked reader in three separate cells. A drive that
// does not answer says so where its folders would be.
#[Swag.TestTag("golden")]
#test
{
    let root    = Testing.tempFilePath("scope-tree-paper-", "")
    let library = Path.combine(root, "Library")
    expect Directory.create(Path.combine(library, "Archive"), recurse: true)
    expect Directory.create(Path.combine(library, "Drafts"))
    defer catch Directory.delete(root, recurse: true)
    expect File.writeAllText(Path.combine(library, "Agenda.txt"), "Planning session\nReview the next two releases.")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: ViewerWindow.MinWidth, height: 510)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)

    let window = workspace.primary
    let absent = Path.combine(root, "Absent")
    setTreeDrives(window, root, [root, absent])
    window.openExplorer(library)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Names)
    explorer.address.breadcrumb.maxVisibleItems = 1
    window.togglePinnedFolder(library)
    Swag.require(window.runCommand(ViewerCommands.FolderTree))
    Swag.require(window.runCommand(SceneCommands.ExplorerPane))
    let tree = unwrap workspace.folderTreeWindow()!.explorer!.folderTree
    completeTreeSelection(ref host, tree, "Library")
    tree.list.expand(unwrap treeFolder(tree, absent))
    completeTreeSelection(ref host, tree, "Library")
    let scene  = unwrap workspace.scene()
    let reader = unwrap scene.views[scene.viewInCell(2)].document
    for index in explorer.shown where not explorer.entries[index].directory
    {
        explorer.activate(index)
    }

    completeQueuedViewerFile(ref host, reader)
    Swag.require(reader.currentFile.count and tree.isVisible())
    nameDrive(tree, root, "C:/")
    nameDrive(tree, absent, "E:/")
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "explorer.foldertree.linked.paper.fr")
}
