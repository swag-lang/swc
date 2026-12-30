#global private

using Core, Gui, Audio, Swagscope.Viewers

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
    Swag.require(reader.paneForm() == .File and
                 Path.equals(reader.currentFile, file) and
                 followedPane(scene, reader) == listing)

    // Cutting and restoring a link names the pane by its number.
    Swag.require(workspace.followPane(reader, 0) and followedPane(scene, reader) == null)
    Swag.require(workspace.followPane(reader, 2) and followedPane(scene, reader) == listing)
    Swag.require(not workspace.followPane(tree, 3))
    Swag.require(not workspace.followPane(listing, 2))
}

// A file opens below a pane, on no link.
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

    Swag.require(workspace.openPane(file, .Below))
    let scene = unwrap workspace.scene()
    Swag.require(scene.views.count == 2 and scene.layout == .Stacked and not scene.hasLinks())
    completeQueuedViewerFile(ref host, paneAt(scene, 1))
    Swag.require(Path.equals(paneAt(scene, 1).currentFile, file))
}

// The bar at the top of a pane leaves and returns with the viewer's commands at the bottom: over
// a film at all times, and on every reader in full screen.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    for name in ["mp4/glint-aac-mjpeg.mp4", "cpp/sample.cpp"]
    {
        var host: Testing.HeadlessHost
        host.setup(960, 680)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.onlineMovies = false
        window.openFile(scopeTestFixturePath(name), remember: false)
        completeQueuedViewerFile(ref host, window)
        for _ in 4_096 where window.currentFile.isEmpty() or window.currentCommands == null
        {
            Threading.Thread.sleep(1_ms)
            host.pump()
            host.fireTimers()
        }

        let film = window.currentView is Viewers.Film.Panel
        if not film
        {
            window.concealViewerBar()
            Swag.require(window.paneBar.isVisible() and window.paneBar.dockStyle == .Top)
        }

        let viewport = host.surface.position
        if not film
        {
            window.setFullScreen(true)
            host.surface.showNormalAt(viewport)
            host.pump()
            window.applyLayout()
        }

        for full in [false, true] where film or full
        {
            if film and full
            {
                window.setFullScreen(true)
                host.surface.showNormalAt(viewport)
                host.pump()
                window.applyLayout()
            }

            window.concealViewerBar()
            Swag.require(not window.paneBar.isVisible() and not window.viewerBarShown)
            let below = window.documentPanel.surfaceRect()
            window.revealViewerBar()

            // Where the foot has nothing to bring back, the top brings nothing back either.
            Swag.require(window.paneBar.isVisible() == window.viewerBar.isLocallyVisible())
            Swag.require(not film or window.paneBar.isVisible())
            Swag.require(window.documentPanel.surfaceRect() == below)
        }
    }
}

// Releases `path` on the workspace at `position`, as the system does after a drag.
func dropOnPanes(workspace: *ViewerWorkspace, path: string, position: Math.Point)->bool
{
    var data: DragData
    data.addFile(path)
    // The pointer rests where it drops, which chooses an edge.
    var over = DragDropEvent{kind: .Over, data: ref data, surfacePos: position, allowed: .Copy}
    discard workspace.dropFiles(ref over)
    if workspace.isDropEdgePending()
    {
        workspace.chooseDropEdge()
    }

    var drop = DragDropEvent{kind: .Drop, data: ref data, surfacePos: position, allowed: .Copy}
    return workspace.dropFiles(ref drop)
}

// The centre of a pane takes a drop into the pane, each edge opens a new pane there, and a narrow
// drop on a following pane cuts its link.
#test
{
    let root   = Testing.tempFilePath("scope-pane-drop-", "")
    let file   = Path.combine(root, "Notes.txt")
    let inside = Path.combine(root, "Inside")
    expect Directory.create(inside, recurse: true)
    defer catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(file, "Notes")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let listing = workspace.primary
    listing.openExplorer(root)
    completeExplorer(ref host, explorerOf(listing))

    // A file released on the right edge of a listing opens beside it, on no link.
    let area = listing.surfaceRect()
    Swag.require(dropOnPanes(workspace, file, {area.right() - 10, area.vertCenter()}))
    let scene = unwrap workspace.scene()
    Swag.require(scene.views.count == 2 and scene.dimensions() == {2, 1} and not scene.hasLinks())
    let reader = paneAt(scene, 1)
    completeQueuedViewerFile(ref host, reader)
    Swag.require(Path.equals(reader.currentFile, file))

    // A folder released at the centre of a reader makes it a listing of that folder.
    let target = reader.surfaceRect()
    Swag.require(dropOnPanes(workspace, inside, target.center()))
    let replaced = paneAt(scene, 1)
    completeQueuedViewerFile(ref host, replaced)
    completeExplorer(ref host, explorerOf(replaced))
    Swag.require(replaced.paneForm() == .Folder and Path.equals(explorerOf(replaced).listing.path, inside))

    // A file released at the centre of a listing is shown in its folder.
    let shown = replaced.surfaceRect()
    Swag.require(dropOnPanes(workspace, file, shown.center()))
    completeExplorer(ref host, explorerOf(replaced))
    Swag.require(replaced.paneForm() == .Folder and Path.equals(replaced.paneFile().toString(), file))

    // On a tree, a folder becomes the place and a file is marked where it stands.
    Swag.require(workspace.setPaneForm(replaced, .Tree))
    Swag.require(dropOnPanes(workspace, inside, replaced.surfaceRect().center()))
    completeExplorer(ref host, explorerOf(replaced))
    Swag.require(replaced.paneForm() == .Tree and Path.equals(explorerOf(replaced).listing.path, inside))
}

// A pane reading files that is given a folder shows its card, with the way to list it; the form
// selector goes there and back, and the tree marks the file it was opened from.
#test
{
    let root = Testing.tempFilePath("scope-pane-card-", "")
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

    Swag.require(workspace.setPaneForm(listing, .File) and listing.paneForm() == .File)
    let card = unwrap listing.folderCard
    Swag.require(Path.equals(listing.cardFolder, root) and card.isVisible() and listing.paneBar.isVisible())
    card.list.sigPressed.call(card.list)
    completeExplorer(ref host, explorerOf(listing))
    Swag.require(listing.paneForm() == .Folder and listing.cardFolder.isEmpty())

    // Reading a file and going to the tree keeps it marked, and the reader lists files again.
    let folder = explorerOf(listing)
    for slot, row in folder.shown where Path.equals(folder.entries[slot].path, file)
    {
        folder.revealRow(row)
        break
    }

    Swag.require(workspace.setPaneForm(listing, .File))
    completeQueuedViewerFile(ref host, listing)
    Swag.require(listing.paneForm() == .File and Path.equals(listing.currentFile, file))
    Swag.require(workspace.setPaneForm(listing, .Tree) and listing.paneForm() == .Tree)
    completeExplorer(ref host, explorerOf(listing))
    let explorer = explorerOf(listing)
    Swag.require(Path.equals(explorer.treeFile, file) and explorer.treeShowsFiles())
    Swag.require(listing.runCommand(ViewerCommands.TreeFiles) and not explorer.treeShowsFiles())
    Swag.require(listing.runCommand(ViewerCommands.TreeFiles) and explorer.treeShowsFiles())
}

// The glyph that starts the bottom line of a following pane cuts its link, and restores it to the
// pane it was cut from; a pane nothing drives shows it only where one could.
#test
{
    let root = Testing.tempFilePath("scope-pane-link-", "")
    expect Directory.create(root, recurse: true)
    defer catch Directory.delete(root, recurse: true)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 1280)
    defer host.shutdown()
    let listing = workspace.primary
    listing.openExplorer(root)
    completeExplorer(ref host, explorerOf(listing))
    Swag.require(not (explorerOf(listing)).linkButton.isLocallyVisible())
    Swag.require(workspace.addPane(.Left, .Tree))
    host.pump()

    let scene = unwrap workspace.scene()
    let tree  = paneAt(scene, 0)
    let link  = (explorerOf(listing)).linkButton
    Swag.require(followedPane(scene, listing) == tree and link.isLocallyVisible())
    Swag.require(listing.paneSource() and not tree.paneSource())
    Swag.require(Utf8.contains(link.toolTip, appStrings().scene_SourceLeft))

    // The tooltip names the pane, whatever folder it shows.
    Swag.require(not Utf8.contains(link.toolTip, unwrap Path.fileName(root)))
    Swag.require(tree.sourceName(1) == appStrings().scene_SourceRight)

    host.clickWnd(link)
    host.pump()
    Swag.require(followedPane(scene, listing) == null and not listing.paneSource())
    Swag.require(link.isLocallyVisible())

    host.clickWnd(link)
    host.pump()
    Swag.require(followedPane(scene, listing) == tree)
}

// A reader that follows a tree shows the card of a folder chosen there, and reads again when a
// file is chosen.
#test
{
    let root   = Testing.tempFilePath("scope-pane-chosen-", "")
    let file   = Path.combine(root, "Notes.txt")
    let inside = Path.combine(root, "Inside")
    expect Directory.create(inside, recurse: true)
    defer catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(file, "Notes")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let tree = workspace.primary
    tree.openExplorer(root)
    completeExplorer(ref host, explorerOf(tree))
    Swag.require(workspace.setPaneForm(tree, .Tree))
    Swag.require(workspace.addPane(.Right, .File))

    let scene  = unwrap workspace.scene()
    let reader = paneAt(scene, 1)
    Swag.require(followedPane(scene, reader) == tree)
    Swag.require(workspace.showLinkedFolderCard(tree, inside))
    Swag.require(Path.equals(reader.cardFolder, inside) and followedPane(scene, reader) == tree)

    Swag.require(workspace.openLinkedExplorerFile(tree, file))
    completeQueuedViewerFile(ref host, reader)
    Swag.require(reader.cardFolder.isEmpty() and Path.equals(reader.currentFile, file))
}

// Clicks `anchor`, opens the Add Pane submenu of the menu it shows and clicks row `row` of it, as
// the pointer would.
func chooseFromAddMenu(host: *Testing.HeadlessHost, anchor: *Wnd, row: u64)
{
    var chosen: bool
    host.app.sigFrame += func|host, row, chosen = ref chosen|(_)
    {
        let menu = host.capturedPopupMenu()
        if deref chosen or not menu
        {
            return
        }

        host.finishAnimations()
        var item = unwrap menu.items[menu.items.count - 1]
        if item.popup == null
        {
            deref chosen = true
            item         = unwrap menu.items[row]
            Swag.require(not item.hidden and not item.disabled and item.icon.isValid())
        }

        let rect  = menu.itemRect(item)
        var point = menu.localToSurface(Math.Point{rect.x + rect.width * 0.5, rect.y + rect.height * 0.5})
        menu.surface!.surfaceToScreen(ref point)
        host.click(point)
    }

    host.clickWnd(anchor)
    for _ in 4
    {
        host.pump()
    }

    host.app.sigFrame.clear()
    Swag.require(chosen)
}

// Every row of the add menu opens its pane, from a lone listing that no tab holds yet as from a
// tree or a file.
#test
{
    let root = Testing.tempFilePath("scope-pane-menu-", "")
    let file = Path.combine(root, "Notes.txt")
    expect Directory.create(root, recurse: true)
    defer catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(file, "Notes")

    for source in [PaneForm.Folder, .Tree, .File]
    {
        for side in [PaneSide.Right, .Left]
        {
            for form, formIndex in PaneSelector.Forms
            {
                var host: Testing.HeadlessHost
                let workspace = testWorkspace(ref host, width: 1280)
                defer host.shutdown()
                let document = workspace.primary
                document.openExplorer(root)
                completeExplorer(ref host, explorerOf(document))
                if source == .Tree
                {
                    Swag.require(workspace.setPaneForm(document, .Tree))
                }
                else if source == .File
                {
                    workspace.openDocument(file)
                    completeQueuedViewerFile(ref host, workspace.activeDocument())
                }

                let pane = workspace.activeDocument()
                pane.applyLayout()
                host.pump()
                let anchor = pane.isExploring() ? (explorerOf(pane)).moreButton : pane.paneBar.more
                Swag.require(anchor.isVisible())

                // The left column comes first: its header, then the three forms; a column break and
                // the right column follow.
                chooseFromAddMenu(ref host, anchor, (side == .Left ? cast(u64, 1) : 6) + formIndex)

                let scene = unwrap workspace.scene()
                Swag.require(scene.views.count == 2)
                let added = paneAt(scene, side == .Left ? 0 : 1)
                Swag.require(added != pane and paneAt(scene, side == .Left ? 1 : 0) == pane)
                Swag.require(added.paneForm() == form or form == .File)
            }
        }
    }
}

// A pane opened by dragging a place out of another one is linked with it: a listing or a tree
// leads what came out of it, one listing and one reader each, and a listing dragged out of a
// reader leads that reader.
#test
{
    let root   = Testing.tempFilePath("scope-pane-drag-", "")
    let file   = Path.combine(root, "Notes.txt")
    let inside = Path.combine(root, "Inside")
    expect Directory.create(inside, recurse: true)
    defer catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(file, "Notes")

    for form in [PaneForm.Folder, .Tree]
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host, width: 1600)
        defer host.shutdown()
        let origin = workspace.primary
        origin.openExplorer(root)
        completeExplorer(ref host, explorerOf(origin))
        Swag.require(workspace.setPaneForm(origin, form))

        workspace.dragSource = origin
        let area = origin.surfaceRect()
        Swag.require(dropOnPanes(workspace, file, {area.right() - 10, area.vertCenter()}))
        let scene  = unwrap workspace.scene()
        let reader = paneAt(scene, 1)
        completeQueuedViewerFile(ref host, reader)
        Swag.require(followedPane(scene, reader) == origin and scene.linked and scene.links.explorer)

        let edge = reader.surfaceRect()
        Swag.require(dropOnPanes(workspace, inside, {edge.right() - 10, edge.vertCenter()}))
        let listing = paneAt(scene, 2)
        completeExplorer(ref host, explorerOf(listing))
        Swag.require(followedPane(scene, listing) == origin and followedPane(scene, reader) == origin)

        let last = listing.surfaceRect()
        Swag.require(dropOnPanes(workspace, file, {last.right() - 10, last.vertCenter()}))
        Swag.require(scene.views.count == 4 and followedPane(scene, paneAt(scene, 3)) == null)
    }

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openDocument(file)
    let reader = workspace.activeDocument()
    completeQueuedViewerFile(ref host, reader)
    workspace.dragSource = reader
    let area = reader.surfaceRect()
    Swag.require(dropOnPanes(workspace, root, {area.x + 10, area.vertCenter()}))
    let scene = unwrap workspace.scene()
    Swag.require(followedPane(scene, reader) == paneAt(scene, 0) and paneAt(scene, 1) == reader)
}

// Choosing a file in a tree that leads no other pane shows nothing. A direct opening reads it in
// the pane of the tree.
#test
{
    let root = Testing.tempFilePath("scope-tree-click-", "")
    let file = Path.combine(root, "Notes.txt")
    expect Directory.create(root, recurse: true)
    defer catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(file, "Notes")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let pane = workspace.primary
    pane.openExplorer(root)
    completeExplorer(ref host, explorerOf(pane))
    Swag.require(workspace.setPaneForm(pane, .Tree))

    explorerOf(pane).openTreeFile(file, direct: false)
    Swag.require(pane.paneForm() == .Tree and pane.pendingFile.isEmpty() and workspace.documentCount() == 1)
    explorerOf(pane).openTreeFile(file, direct: true)
    completeQueuedViewerFile(ref host, pane)
    Swag.require(pane.paneForm() == .File and Path.equals(pane.currentFile, file))
}

// An emptied view keeps its place among the others and takes the next file.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let files = [scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("srt/sample.srt")]
    workspace.openScene(files, .Columns3)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let first = paneAt(scene, 0)
    let last  = paneAt(scene, 2)
    let place = last.position
    workspace.closeDocument(first)
    Swag.require(scene.views.count == 3 and paneAt(scene, 0) == first and last.position == place)
    Swag.require(workspace.isEmptyView(first) and not workspace.isEmptyView(last))

    // Leaving the tab and coming back shows the same empty view.
    workspace.openDocument(files[0], newTab: true)
    openViews(ref host, workspace)
    workspace.selectScene(0)
    openViews(ref host, workspace)
    let again = unwrap workspace.scene()
    Swag.require(again.views.count == 3 and workspace.isEmptyView(paneAt(again, 0)))

    workspace.replaceDocument(again.viewInCell(0), files[1])
    openViews(ref host, workspace)
    Swag.require(again.views.count == 3 and Path.equals(paneAt(again, 0).currentFile, files[1]))
}

// The cross of an emptied view stands where the cross of its file stood. Two quick clicks there
// empty the view, then close it, although the second press arrives as a double click.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("cpp/sample.cpp")], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let pane  = paneAt(scene, 1)
    var at    = pane.paneBar.close.surfaceRect().center()
    host.surface.surfaceToScreen(ref at)
    host.click(at)
    Swag.require(scene.views.count == 2 and workspace.isEmptyView(pane))
    host.doubleClick(at)
    host.mouseUp(at)
    host.pump()
    Swag.require(scene.views.count == 1)
}

// The cross of an empty view keeps its press while frames go by, as a real click
// lasts several of them.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("cpp/sample.cpp")], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let pane  = paneAt(scene, 1)
    workspace.closeDocument(pane)
    discard host.renderSettled(ref host.surfaceWnd)
    let cross = pane.home.empty!.closePane
    var at    = cross.surfaceRect().center()
    host.surface.surfaceToScreen(ref at)
    host.moveMouse(at)
    pane.home.applyLayout()
    discard host.renderSettled(ref host.surfaceWnd)
    host.mouseDown(at)
    pane.home.applyLayout()
    discard host.renderSettled(ref host.surfaceWnd)
    host.mouseUp(at)
    host.pump()
    Swag.require(scene.views.count == 1)
}

// Every empty pane looks the same, chosen or not. Only a linked one speaks of the Explorer, and a
// cell nobody chose can be linked from its own foot.
#test
{
    let folder = Testing.tempFilePath("scope-empty-link-", "")
    let file   = Path.combine(folder, "Alpha.txt")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllText(file, "Alpha")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.primary.openExplorer(folder)
    completeExplorer(ref host, unwrap workspace.primary.explorer)
    Swag.require(workspace.primary.runCommand(SceneCommands.Layouts[4]))
    discard host.renderSettled(ref host.surfaceWnd)
    let scene = unwrap workspace.scene()
    let hole  = unwrap workspace.emptyPanes[1]
    let words = appStrings()
    Swag.require(hole.isVisible() and hole.openButton.isVisible() and hole.exploreButton.isVisible())
    Swag.require(hole.link.isVisible() and hole.invitation() == words.home_VacantInvite)

    // Choosing the cell moves nothing.
    let button = hole.openButton.surfaceRect()
    let cross  = hole.closePane.surfaceRect()
    let link   = hole.link.surfaceRect()
    workspace.focusVacancy(1)
    discard host.renderSettled(ref host.surfaceWnd)
    let chosen = unwrap (unwrap workspace.vacancy).home.empty
    Swag.require(not hole.isVisible())
    Swag.require(chosen.openButton.surfaceRect() == button and
                 chosen.closePane.surfaceRect() == cross and
                 chosen.link.surfaceRect() == link)
    Swag.require(chosen.invitation() == words.home_VacantInvite)

    // The link of another cell nobody chose joins it to the Explorer.
    let other = unwrap workspace.emptyPanes[2]
    host.clickWnd(other.link)
    host.pump()
    let pane = unwrap scene.views[scene.viewInCell(2)].document
    Swag.require(pane.paneSource() == workspace.primary and workspace.isEmptyView(pane))
    discard host.renderSettled(ref host.surfaceWnd)
    let empty = unwrap pane.home.empty
    Swag.require(empty.link.isVisible() and empty.invitation() == words.home_LinkedInvite)

    // The same glyph cuts the link again, then restores it.
    host.clickWnd(empty.link)
    Swag.require(not pane.paneSource() and empty.invitation() == words.home_VacantInvite and empty.link.isVisible())
    host.clickWnd(empty.link)
    Swag.require(pane.paneSource() == workspace.primary)
    Swag.require(workspace.openLinkedExplorerFile(workspace.primary, file))
    completeQueuedViewerFile(ref host, pane)
    Swag.require(Path.equals(pane.currentFile, file))
}

// A file opened directly in a pane leaves its link; an Explorer leads one reader, so that every
// chain shown is one that works.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let folder = expect Path.absolute(scopeTestFixturePath("cpp"))
    workspace.primary.openExplorer(folder)
    completeExplorer(ref host, unwrap workspace.primary.explorer)
    Swag.require(workspace.openExplorerSetup(explorers: 1))
    let scene  = unwrap workspace.scene()
    let reader = unwrap scene.views[scene.viewInCell(1)].document
    Swag.require(reader.paneSource() == workspace.primary)

    // Each tool of the bottom line has its place from its first frame, whatever the viewer. Only
    // the events of the window run here, since the test helpers lay the line out again.
    let guide = Testing.tempFilePath("scope-line-tools-", ".md")
    defer catch File.delete(guide)
    var words: String
    for index in 4000
    {
        words.append(Format.toString("Paragraph % of a guide.\n\n", index))
    }

    discard expect File.writeAllText(guide, words)
    let code = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    for path in [code.toString(), guide.toString(), code.toString()]
    {
        Swag.require(workspace.openLinkedExplorerFile(workspace.primary, path))
        Threading.waitUntil("the viewer to take the pane", func|host = ref host, reader, path|()->bool
        {
            Threading.Thread.sleep(1_ms)
            host.pump()
            host.fireTimers()
            let line = reader.readingLine
            for tool in line.contributions() where line.isVisible() and tool.position.width > 0
            {
                Swag.require(tool.position.x > line.clientRect().horzCenter())
            }

            return Path.equals(reader.currentFile, path) and not reader.openingRequest and not reader.outgoingView
        })
    }

    completeQueuedViewerFile(ref host, reader)
    workspace.replaceDocument(scene.viewIndex(reader), scopeTestFixturePath("txt/comprehensive.txt"))
    completeQueuedViewerFile(ref host, reader)
    Swag.require(reader.paneSource() == workspace.primary)

    // A second reader takes the place of the first only when asked to.
    workspace.selectView(scene.viewIndex(workspace.primary))
    Swag.require(workspace.addPane(.Right, .File))
    let second = workspace.activeDocument()
    Swag.require(not second.paneSource() and reader.paneSource() == workspace.primary)
    Swag.require(workspace.followPane(second, scene.cellOf(scene.viewIndex(workspace.primary)) + 1))
    Swag.require(second.paneSource() == workspace.primary and not reader.paneSource())
}

// A restart brings back the links as they were: a chain cut stays cut.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let folder = expect Path.absolute(scopeTestFixturePath("cpp"))
    workspace.primary.openExplorer(folder)
    completeExplorer(ref host, unwrap workspace.primary.explorer)
    Swag.require(workspace.openExplorerSetup(explorers: 2))
    for cut in [false, true]
    {
        let scene  = unwrap workspace.scene()
        let middle = unwrap scene.views[scene.viewInCell(1)].document
        let reader = unwrap scene.views[scene.viewInCell(2)].document
        Swag.require(middle.paneSource() != null and reader.paneSource() == middle)
        if cut
        {
            Swag.require(workspace.followPane(middle, 0) and workspace.followPane(reader, 0))
        }

        let saved = saveViewerState(workspace.primary)
        loadViewerState(workspace.primary, saved.toSlice())
        workspace.restoreScenes()
        host.pump()
        discard host.renderSettled(ref host.surfaceWnd)
        let restored = unwrap workspace.scene()
        Swag.require(restored.cellCount() == 3)
        Swag.require(restored.hasLinks() == not cut)
        if not cut
        {
            Swag.require(restored.sourceOf(restored.viewInCell(1)) == restored.viewInCell(0) and
                         restored.sourceOf(restored.viewInCell(2)) == restored.viewInCell(1))
        }
    }
}
