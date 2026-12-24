#global private

using Core, Gui

func followedPane(scene: *const ViewerScene, document: *ViewerWindow)->maybe *ViewerWindow
{
    let source = scene.sourceOf(scene.viewIndex(document))
    return source == Swag.U64.Max ? null : scene.views[source].document
}

func explorerOf(window: *ViewerWindow)->*Explorer
{
    return unwrap window.explorer
}

func paneAt(scene: *const ViewerScene, cell: u64)->*ViewerWindow
{
    return unwrap scene.views[scene.viewInCell(cell)].document
}

// Adding panes on either side links a tree to the listing beside it and a listing to what it
// drives; changing the form of a pane keeps its place and its links.
#test
{
    let root = Testing.tempFilePath("scope-panes-", "")
    let file = Path.combine(root, "Notes.txt")
    expect Directory.create(Path.combine(root, "Inside"), recurse: true)
    defer catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(file, "Notes")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let listing = workspace.primary
    listing.openExplorer(root)
    completeExplorer(ref host, explorerOf(listing))

    listing.sendCommand!{PaneAddOptions}(PaneCommands.Add, {side: PaneSide.Left, kind: PaneForm.Tree})
    let scene = unwrap workspace.scene()
    Swag.require(scene.views.count == 2 and scene.dimensions() == {2, 1})
    let tree = paneAt(scene, 0)
    Swag.require(tree.paneForm() == .Tree and listing.paneForm() == .Folder)
    Swag.require(followedPane(scene, listing) == tree and followedPane(scene, tree) == null)

    // The chosen file of the listing fills a reader on its right, which the listing then drives.
    workspace.selectView(scene.viewIndex(listing))
    let explorer = explorerOf(listing)
    for slot, row in explorer.shown where Path.equals(explorer.entries[slot].path, file)
    {
        explorer.revealRow(row)
        break
    }

    Swag.require(workspace.addPane(.Right, .File))
    let reader = paneAt(scene, 2)
    completeQueuedViewerFile(ref host, reader)
    Swag.require(scene.dimensions() == {3, 1} and Path.equals(reader.currentFile, file))
    Swag.require(followedPane(scene, reader) == listing and reader.paneForm() == .File)

    // A tree shows the same place, and a listing returns to it.
    Swag.require(workspace.setPaneForm(listing, .Tree) and listing.paneForm() == .Tree)
    Swag.require(followedPane(scene, listing) == tree and followedPane(scene, reader) == listing)
    Swag.require(workspace.setPaneForm(listing, .Folder) and listing.paneForm() == .Folder)
    completeExplorer(ref host, explorerOf(listing))
    Swag.require(Path.equals((explorerOf(listing)).listing.path, root))

    // A reader becomes the listing of its file's folder, with the file chosen, and back.
    Swag.require(workspace.setPaneForm(reader, .Folder) and reader.paneForm() == .Folder)
    completeExplorer(ref host, explorerOf(reader))
    Swag.require(Path.equals(reader.paneFile().toString(), file))
    Swag.require(workspace.setPaneForm(reader, .File))
    completeQueuedViewerFile(ref host, reader)
    Swag.require(reader.paneForm() == .File and Path.equals(reader.currentFile, file) and followedPane(scene, reader) == listing)

    // Cutting and restoring a link names the pane by its number.
    Swag.require(workspace.followPane(reader, 0) and followedPane(scene, reader) == null)
    Swag.require(workspace.followPane(reader, 2) and followedPane(scene, reader) == listing)
    Swag.require(not workspace.followPane(tree, 3))
    Swag.require(not workspace.followPane(listing, 2))
}

// A lone folder cannot become a file while nothing is chosen, and a place opens below a pane.
#test
{
    let root = Testing.tempFilePath("scope-panes-below-", "")
    let file = Path.combine(root, "Notes.txt")
    expect Directory.create(root, recurse: true)
    defer catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(file, "Notes")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let listing = workspace.primary
    listing.openExplorer(root)
    completeExplorer(ref host, explorerOf(listing))
    Swag.require(not workspace.canSetPaneForm(listing, .File))

    Swag.require(workspace.openPane(file, .Below))
    let scene = unwrap workspace.scene()
    Swag.require(scene.views.count == 2 and scene.layout == .Stacked and not scene.hasLinks())
    completeQueuedViewerFile(ref host, paneAt(scene, 1))
    Swag.require(Path.equals(paneAt(scene, 1).currentFile, file))
}
