#global private

using Core, Gui

// Turning privacy off does not serialize a private visit; a later public visit may be saved.
#test
{
    let root  = Testing.tempFilePath("scope-private-visit-", "")
    let other = Path.combine(root, "other")
    expect Directory.create(other, recurse: true)
    defer catch Directory.delete(root, recurse: true)
    var publisher: File.MountPrivacyPublisher
    expect publisher.open(root, true)
    var host: Testing.HeadlessHost
    host.setup(880, 560)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(root)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.filter.setText("private-visit-filter")
    publisher.setPrivateMode(false)
    let privateSave = saveViewerState(window)
    Swag.require(window.folderViews.isEmpty() and explorer.privateView)
    Swag.require(not Utf8.contains(privateSave.toString(), "private-visit-filter"))

    explorer.navigate(other)
    completeExplorer(ref host, explorer)
    explorer.navigate(root)
    completeExplorer(ref host, explorer)
    let publicSave = saveViewerState(window)
    Swag.require(not explorer.privateView and window.folderViews.count == 2)
    Swag.require(window.privacy.folderView(other, "")!.query.isEmpty())
    Swag.require(Utf8.contains(publicSave.toString(), "private-visit-filter"))
}

// Returning to a folder restores its complete presentation and the surviving selection.
#test
{
    let root   = Testing.tempFilePath("scope-folder-view-", "")
    let first  = Path.combine(root, "first")
    let second = Path.combine(root, "second")
    expect Directory.create(first, recurse: true)
    expect Directory.create(second)
    defer catch Directory.delete(root, recurse: true)
    for index in 24
    {
        discard expect File.writeAllText(Path.combine(first, Format.toString("item-%{02}.txt", index)), "text")
    }

    var host: Testing.HeadlessHost
    host.setup(880, 560)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.openExplorer(first)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Large)
    explorer.forceBoard(true, .Grid)
    explorer.setArtworkSource(.Local)
    explorer.setTileCaption(false)
    explorer.setKindFilter(.Documents)
    explorer.filter.setText("item")
    explorer.sortBy(2, true)
    Swag.require(not explorer.load.started)
    explorer.grid.select(8)
    explorer.scroll.setScrollPos(0, 100)
    let selected = explorer.entries[explorer.selected].path
    let scroll   = explorer.scroll.scrollPosition()

    explorer.navigate(second)
    completeExplorer(ref host, explorer)
    explorer.setMode(.Details)
    explorer.setKindFilter(.All)
    explorer.filter.setText("")
    explorer.sortBy(0, false)
    completeExplorer(ref host, explorer)
    explorer.navigate(first)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.mode == .Large and explorer.forced and explorer.forcedBoard == .Grid)
    Swag.require(explorer.artworkSource == .Local and explorer.kindFilter == .Documents)
    Swag.require(not explorer.showTileCaption)
    Swag.require(explorer.sortColumn == 2 and explorer.descending and explorer.filter.text() == "item")
    Swag.require(explorer.selected < explorer.entries.count and explorer.entries[explorer.selected].path == selected)
    Swag.require(explorer.scroll.scrollPosition() == scroll)

    let saved = saveViewerState(window)
    window.folderViews.clear()
    loadViewerState(window, cast([..] const u8, saved))
    let state = unwrap window.privacy.folderView(first, "")
    Swag.require(state.savedMode() == .Large and
                 not state.showTileCaption and
                 state.descending and
                 state.query == "item")
}

// A folder view as Scope saved it while it had a list of names alone.
private enum FormerExplorerMode { Names, Details, Small, Medium, Large, Auto, Tree }
private struct FormerFolderView
{
    path: String
    mode: FormerExplorerMode
}

// The modes of an older profile keep their meaning, and its lists of names become details.
#test
{
    var fields:     Serialization.Value
    var serializer: Serialization.Serializer
    var views:      Array!{FormerFolderView}
    for mode, index in [FormerExplorerMode.Names, .Details, .Small, .Medium, .Large, .Auto]
    {
        views.add({path: Format.toString("X:/view%", index), mode: mode})
    }

    expect serializer.startNamed(ref fields, true)
    expect serializer.beginSection(.Unordered)
    expect serializer.serialize("ViewerWindow.folderViews", ref views)
    expect serializer.endSection()
    expect serializer.end()
    let wire = encodeTestState(fields)

    var host: Testing.HeadlessHost
    host.setup(880, 560)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    loadViewerState(window, wire.toSlice())
    for mode, index in [ExplorerMode.Details, .Details, .Small, .Medium, .Large, .Auto]
    {
        let state = unwrap window.privacy.folderView(Format.toString("X:/view%", index), "")
        Swag.require(state.savedMode() == mode)
    }
}

// A public-to-private switch redacts saved views and clears explicit modes.
#test
{
    let root = Testing.tempFilePath("scope-private-folder-view-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root)
    var publisher: File.MountPrivacyPublisher
    expect publisher.open(root, false)
    var host: Testing.HeadlessHost
    host.setup(880, 560)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.privacy.rememberFolderView({path: root, mode: cast(s32, ExplorerMode.Small), query: "private-filter", descending: true})
    window.privacy.rememberFolderView({path: root, folder: "inside/", mode: cast(s32, ExplorerMode.Details)})
    Swag.require(window.folderViews.count == 2)
    publisher.setPrivateMode(true)
    let saved = saveViewerState(window)
    Swag.require(window.folderViews.isEmpty() and window.privacy.folderViews.count == 2)
    Swag.require(not Utf8.contains(saved.toString(), root.toString()) and
                 not Utf8.contains(saved.toString(), "private-filter"))
    Swag.require(window.privacy.folderView(root, "")!.savedMode() == .Auto)
    Swag.require(window.privacy.folderView(root, "inside/")!.savedMode() == .Auto)
    publisher.close()
    Swag.require(window.privacy.folderView(root, "")!.query == "private-filter")
}

// Auto counts supported visual files among all immediate entries, independently of filtering.
#test
{
    let root  = Testing.tempFilePath("scope-auto-mode-", "")
    let media = Path.combine(root, "Media")
    let mixed = Path.combine(root, "Mixed")
    let empty = Path.combine(root, "Empty")
    expect Directory.create(Path.combine(media, "Nested"), recurse: true)
    expect Directory.create(mixed)
    expect Directory.create(empty)
    defer catch Directory.delete(root, recurse: true)

    for name in ["Photo.JPG", "Film.mp4", "Scene.glb", "Notes.txt"]
    {
        discard expect File.writeAllText(Path.combine(media, name), "")
    }

    for name in ["Photo.JPG", "Film.mp4", "Track.wav", "Notes.txt"]
    {
        discard expect File.writeAllText(Path.combine(mixed, name), "")
    }

    var host: Testing.HeadlessHost
    host.setup(880, 560)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    window.openExplorer(media)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(explorer.modeChoice == .Auto and explorer.mode == .Medium)
    var pictureTinted: bool
    for ref entry, index in explorer.entries where entry.name == "Photo.JPG"
    {
        pictureTinted = explorer.entryIcon(index).color == explorer.themeColors().fileKind_Image
    }

    Swag.require(pictureTinted)
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.ModeAuto).checked)
    explorer.filter.setText("Notes")
    Swag.require(explorer.mode == .Medium)

    // Selecting the already visible layout still creates a manual choice.
    Swag.require(window.runWindowCommand(ViewerCommands.Modes[2], []))
    Swag.require(explorer.modeChoice == .Medium)
    Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.ModeAuto).checked)

    explorer.navigate(mixed)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.modeChoice == .Auto and explorer.mode == .Details)
    explorer.navigate(empty)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.modeChoice == .Auto and explorer.mode == .Details)

    explorer.navigate(media)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.modeChoice == .Medium)
    let commands = expect window.lens.listMcpCommands(#raw """{"query":"scope.explore.mode.auto"}""")
    Swag.require(Utf8.contains(commands, ViewerCommands.ModeAuto) and
                 Utf8.contains(commands, appStrings().help_ExploreModeAuto))
    let command = expect window.lens.runMcpCommand(#raw """{"name":"scope.explore.mode.auto"}""")
    Swag.require(Utf8.contains(command, "queued"))
    host.pumpPostedEvents()
    Swag.require(explorer.modeChoice == .Auto and explorer.mode == .Medium)
    let reading = expect window.lens.runMcpCommand(#raw """{"name":"scope.explore.mode.get"}""")
    Swag.require(Utf8.contains(reading, #raw """"choice":""") and Utf8.contains(reading, #raw """"layout":"""))
    let saved = saveViewerState(window)
    window.folderViews.clear()
    loadViewerState(window, cast([..] const u8, saved))
    Swag.require(window.privacy.folderView(media, "")!.savedMode() == .Auto)
}

// A private folder accepts a manual view for this visit and returns to Auto on reopening.
#test
{
    let root   = Testing.tempFilePath("scope-private-mode-", "")
    let folder = Path.combine(root, "Private")
    let other  = Path.combine(root, "Other")
    expect Directory.create(folder, recurse: true)
    expect Directory.create(other)
    defer catch Directory.delete(root, recurse: true)
    var publisher: File.MountPrivacyPublisher
    expect publisher.open(folder, true)

    var host: Testing.HeadlessHost
    host.setup(880, 560)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Large)
    Swag.require(explorer.modeChoice == .Large and explorer.mode == .Large)

    window.sendCommandEvent(ViewerCommands.Places)
    window.openExplorer(folder)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.modeChoice == .Auto and explorer.mode == .Details)
    explorer.setMode(.Large)

    explorer.navigate(other)
    completeExplorer(ref host, explorer)
    let saved = saveViewerState(window)
    Swag.require(not Utf8.contains(saved.toString(), folder.toString()))
    explorer.navigate(folder)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.modeChoice == .Auto and explorer.mode == .Details)
}

// An Explorer panel can be retired and reopened in another scene with its own folder mode.
#test
{
    let folder = Testing.tempFilePath("scope-workspace-folder-mode-", "")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    let fileName = Path.combine(folder, "File.txt")
    discard expect File.writeAllText(fileName, "text")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openDocument(fileName)
    openViews(ref host, workspace)
    workspace.openDocument(folder)
    openViews(ref host, workspace)
    let second = workspace.activeDocument()
    Swag.require(second != workspace.primary and second.isExploring())
    let explorer = unwrap second.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Details)

    workspace.closeScene(workspace.active)
    workspace.activeDocument().openExplorer(folder)
    let returned = unwrap workspace.activeDocument().explorer
    completeExplorer(ref host, returned)
    Swag.require(returned.mode == .Details)
}
