#global private

using Core, Gui, Pixel

func assertExplorerRenderStable(host: *Testing.HeadlessHost, window: *ViewerWindow, explorer: *Explorer)
{
    let before = host.renderSettled(window)
    let after  = host.render(window)
    let rect   = explorer.surfaceRect()
    var changed: u32
    for y in cast(s32, rect.height)
    {
        for x in cast(s32, rect.width)
        {
            let px = cast(s32, rect.x) + x
            let py = cast(s32, rect.y) + y
            if before.pixelColor(px, py) != after.pixelColor(px, py)
            {
                changed += 1
            }
        }
    }

    Swag.require(changed == 0)
}

// Reports whether `button` measures its glyph and its air alone, without the command's words.
func iconOnlyWidth(button: *IconButton)->bool => button.itf.measureContent({}).x <= button.icon.sizeX + button.padding.x + button.padding.z

// Folder pinning and the linked pane keep their command identity and tooltip without drawing the
// command label, even once the command state has written its name on the button.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(scopeTestFixtureDirectory())
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    window.applyLayout()
    window.updateCommandState()

    Swag.require(explorer.pinFolder.isLocallyVisible())
    Swag.require(explorer.pinFolder.flags.has(.IconOnly))
    Swag.require(iconOnlyWidth(explorer.pinFolder))
    Swag.require(explorer.pinFolder.toolTip == appStrings().explore_PinFolder)
    Swag.require(explorer.paneButton.flags.has(.IconOnly))
    Swag.require(iconOnlyWidth(explorer.paneButton))
}

// The caption action stays selected while the information sheet is open and closes it again.
#[Swag.TestTag("explorer-info-close")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    host.surface.updateFlags(SurfaceFlags.StandardWindow | SurfaceFlags.NoShadow)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let data   = scopeTestFixtureDirectory()
    window.openExplorer(data)
    let explorer = unwrap window.explorer
    for 16
    {
        if not explorer.load.started
        {
            break
        }

        explorer.load.task.wait()
        host.pump()
    }

    Swag.require(not explorer.load.started)
    window.applyLayout()

    let grid     = explorer.grid.position
    let viewport = explorer.scroll.position
    explorer.showInformation()
    Swag.require(explorer.grid.position == grid and explorer.scroll.position == viewport)
    Swag.require(window.informationCaptionButton.isChecked)
    Swag.require(window.informationCaptionButton.isLocallyVisible())

    host.clickWnd(window.informationCaptionButton)
    host.pump()
    Swag.require(not window.informationCaptionButton.isChecked)

    Swag.require(not window.infoSheet.isLocallyVisible())
    Swag.require(explorer.grid.position == grid and explorer.scroll.position == viewport)
}

// Filtering ignores case, narrows the shown indices, and restores the full listing when cleared.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    explorer.setMode(.Names)
    for name in ["Alpha.txt", "Beta.md", "Alpine.png"]
    {
        explorer.entries.add({name: name, attempted: true})
    }

    explorer.fill()

    explorer.filter.setText("AL")
    Swag.require(explorer.shown.count == 2)
    Swag.require(explorer.entries[explorer.shown[0]].name == "Alpha.txt")
    Swag.require(explorer.entries[explorer.shown[1]].name == "Alpine.png")

    explorer.filter.setText("bEtA.MD")
    Swag.require(explorer.shown.count == 1 and explorer.entries[explorer.shown[0]].name == "Beta.md")
    explorer.filter.setText("missing")
    Swag.require(explorer.shown.isEmpty())
    explorer.filter.setText("")
    Swag.require(explorer.shown.count == explorer.entries.count)
}

// Sorting uses the selected field, keeps folders first, and reverses file order when descending.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let dataDirectory = Path.combine(testSourceRoot(), "fixtures")
    var listing: ExplorerListing
    var load:    ExplorerListingLoad
    load.start(dataDirectory, "", 0, false, ref host.surfaceWnd)
    Swag.require(load.finish(ref listing).isEmpty())

    for index in 1 until listing.entries.count
    {
        let previous = ref listing.entries[index - 1]
        let current  = ref listing.entries[index]
        Swag.require(previous.directory or not current.directory)
        if previous.directory == current.directory
        {
            Swag.require(Text.compareNames(previous.name, current.name) <= 0)
        }
    }

    load.start(dataDirectory, "", 2, false, ref host.surfaceWnd)
    Swag.require(load.finish(ref listing).isEmpty())
    for index in 1 until listing.entries.count
    {
        let previous = ref listing.entries[index - 1]
        let current  = ref listing.entries[index]
        Swag.require(previous.directory or not current.directory)
        if not previous.directory and not current.directory
        {
            Swag.require(previous.size <= current.size)
        }
    }

    load.start(dataDirectory, "", 2, true, ref host.surfaceWnd)
    Swag.require(load.finish(ref listing).isEmpty())
    for index in 1 until listing.entries.count
    {
        let previous = ref listing.entries[index - 1]
        let current  = ref listing.entries[index]
        Swag.require(previous.directory or not current.directory)
        if not previous.directory and not current.directory
        {
            Swag.require(previous.size >= current.size)
        }
    }
}

// Every sort field has a deterministic order in both directions, including ties and folders.
#test
{
    for column in 4
    {
        for descending in [false, true]
        {
            var load: ExplorerListingLoad
            load.sortColumn = cast(u32, column)
            load.descending = descending
            load.result.entries.add({name: "track10.txt", size: 10, modified: "2026-02-01 00:00"})
            load.result.entries.add({name: "Folder", directory: true})
            load.result.entries.add({name: "track2.md", size: 20, modified: "2026-01-01 00:00"})
            load.result.entries.add({name: "readme.txt", size: 5, modified: "2026-03-01 00:00"})
            load.result.entries.add({name: "a.md", size: 20, modified: "2026-01-01 00:00"})
            load.sortEntries()

            for index in 1 until load.result.entries.count
            {
                let previous = ref load.result.entries[index - 1]
                let current  = ref load.result.entries[index]
                Swag.require(previous.directory or not current.directory)
                if previous.directory or current.directory
                {
                    continue
                }

                var order: s32
                switch column
                {
                case 1: order = Latin1.compareNatural(Path.extension(previous.name) orelse "",
                                                      Path.extension(current.name) orelse "")

                case 2:  order = previous.size == current.size ? 0 : (previous.size < current.size ? -1 : 1)
                case 3:  order = Latin1.compareNatural(previous.modified, current.modified)
                default: order = Latin1.compareNatural(previous.name, current.name)
                }

                if order == 0
                {
                    order = Latin1.compareNatural(previous.name, current.name)
                }

                Swag.require(descending ? order >= 0 : order <= 0)
            }
        }
    }
}

// Double-clicking a folder and a file works through the list; closing the viewer restores the
// folder, mode, and selection, and Return opens the selected file through the keyboard path.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let root   = Gui.Testing.tempFilePath("scope-explorer-flow-", "")
    let nested = Path.combine(root, "Nested")
    expect Directory.create(root)
    expect Directory.create(nested)
    let file = Path.combine(nested, "readme.txt")
    discard expect File.writeAllText(file, "Explorer round trip")
    defer discard catch Directory.delete(root, recurse: true)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(root)
    let explorer = unwrap window.explorer
    for 16
    {
        if not explorer.load.started
        {
            break
        }

        explorer.load.task.wait()
        host.pump()
    }

    Swag.require(not explorer.load.started and explorer.entries.count == 1)
    explorer.suspend()
    for preview in explorer.previews where preview.started
    {
        preview.task.wait()
        host.pump()
    }

    explorer.setMode(.Names)
    window.applyLayout()
    var listRect = explorer.list.listView.surfaceRect()
    var rowPoint = Math.Point{listRect.x + 32, listRect.y + explorer.list.lineHeight() * 0.5}
    host.click(rowPoint)
    Swag.require(explorer.selected == 0)
    host.doubleClick(rowPoint)
    for 16
    {
        if not explorer.load.started
        {
            break
        }

        explorer.load.task.wait()
        host.pump()
    }

    Swag.require(explorer.listing.path == (expect Path.absolute(nested)) and explorer.entries.count == 1)
    explorer.setMode(.Details)
    Swag.require(explorer.mode == .Details and explorer.list.lineCount() == 1)
    window.applyLayout()
    listRect = explorer.list.listView.surfaceRect()
    rowPoint = Math.Point{listRect.x + 32, listRect.y + explorer.list.lineHeight() * 0.5}
    host.click(rowPoint)
    Swag.require(explorer.selected == 0)
    host.doubleClick(rowPoint)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView != null and window.currentFile == (expect Path.absolute(file)))
    Swag.require(not explorer.isLocallyVisible())

    window.closeFile()
    completeViewerRetirement(ref host, window)
    Swag.require(explorer.isLocallyVisible() and explorer.folder.isEmpty())
    Swag.require(explorer.listing.path == (expect Path.absolute(nested)))
    Swag.require(explorer.mode == .Details and explorer.selected == 0)
    assertExplorerRenderStable(ref host, window, explorer)

    explorer.setMode(.Names)
    window.applyLayout()
    host.focus(explorer.list.listView)
    host.keyPress(.Return)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView != null and window.currentFile == (expect Path.absolute(file)))
    window.closeFile()
    host.pump()
    Swag.require(explorer.mode == .Names and explorer.selected == 0)
    assertExplorerRenderStable(ref host, window, explorer)

    window.closeFile()
    Swag.drainWork()
    host.pump()
    if window.startupTimer
    {
        host.fireTimer(window.startupTimer)
    }

    Swag.require(not window.explorerActive and window.home.isLocallyVisible())
}

// A drag begins on the row or tile of a file or folder, while clicks keep their usual route.
#test
{
    let root = Testing.tempFilePath("scope-drag-", "")
    expect Directory.create(Path.combine(root, "Folder"), recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    let path = Path.combine(root, "Source file.txt")
    expect File.writeAllText(path, "Drag source")

    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(root)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(explorer.shown.count == 2)

    for mode in [ExplorerMode.Details, .Medium]
    {
        explorer.setMode(mode)
        window.applyLayout()
        let source      = mode == .Details ? cast(*Wnd, explorer.list.listView) : cast(*Wnd, explorer.grid)
        let folder      = mode == .Details ? explorer.list.cellTextRect(0, 0) : explorer.grid.tileRect(0)
        let file        = mode == .Details ? explorer.list.cellTextRect(1, 0) : explorer.grid.tileRect(1)
        let folderPoint = source.localToSurface(folder.center())
        let filePoint   = source.localToSurface(file.center())

        host.mouseDown(folderPoint)
        Swag.require(Path.equals(explorer.dragPath, Path.combine(root, "Folder")) and host.app.mouseCapture() == source)
        host.mouseUp(folderPoint)
        Swag.require(explorer.dragPath.isEmpty() and host.app.mouseCapture() == null)
        Swag.require(explorer.selected == explorer.shown[0])

        host.mouseDown(filePoint)
        Swag.require(Path.equals(explorer.dragPath, path) and host.app.mouseCapture() == source)
        host.moveMouse(filePoint)
        Swag.require(host.app.mouseCapture() == source)
        host.mouseUp(filePoint)
        Swag.require(explorer.dragPath.isEmpty() and host.app.mouseCapture() == null)
        Swag.require(explorer.selected == explorer.shown[1])

        host.mouseDown(filePoint)
        let outside = Math.Point{source.surfaceRect().right() + 32, filePoint.y}
        host.moveMouse(outside)
        Swag.require(explorer.dragPath.isEmpty() and host.app.mouseCapture() == null)
        host.mouseUp(outside)
        Swag.require(window.currentFile.isEmpty() and File.exists(path))
    }
}

// Hover marks a thumbnail with the theme's stronger edge in both palettes.
#test
{
    for light in [false, true]
    {
        var host: Testing.HeadlessHost
        host.setup(960, 640)
        if light
        {
            host.theme.setLight()
        }
        else
        {
            host.theme.setDark()
        }

        host.notify(.ThemeChanged)

        let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        let explorer = Explorer.create(window.documentPanel, window)
        window.explorer       = explorer
        window.explorerActive = true
        explorer.entries.add({name: "Hover target.txt", attempted: true})
        explorer.setMode(.Medium)
        explorer.show()
        window.applyLayout()

        let tile      = explorer.grid.tileRect(0)
        let before    = host.render(window)
        let tilePoint = explorer.grid.localToSurface(Math.Point{tile.x, tile.y})
        let point     = explorer.grid.localToSurface(Math.Point{tile.horzCenter(), tile.y + 1})
        host.moveMouse(point)
        Swag.require(explorer.grid.hovered == 0)

        let after = host.render(window)
        var changed: u32
        for y in cast(s32, tile.height)
        {
            for x in cast(s32, tile.width)
            {
                let px = cast(s32, tilePoint.x) + x
                let py = cast(s32, tilePoint.y) + y
                if before.pixelColor(px, py) != after.pixelColor(px, py)
                {
                    changed += 1
                }
            }
        }

        Swag.require(changed > 0)
    }
}

// Shift extends and retracts the range from one anchor in the list and thumbnail views.
#test
{
    let folder = Gui.Testing.tempFilePath("scope-shift-selection-", "")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    for name in ["Alpha.txt", "Beta.txt", "Gamma.txt", "Omega.txt"]
    {
        discard expect File.writeAllText(Path.combine(folder, name), name)
    }

    var host: Gui.Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.primary.openExplorer(folder)
    let explorer = unwrap workspace.primary.explorer
    completeExplorer(ref host, explorer)

    explorer.setMode(.Names)
    explorer.list.setFocusedIndex(0)
    explorer.list.selectLine(0)
    explorer.focusContent()
    host.keyPress(.Down, .Shift)
    explorer.fill(preserveListSelection: true)
    host.keyPress(.Down, .Shift)

    let selectedCount = explorer.selectionPaths().count
    Swag.require(selectedCount == 3 and explorer.selected == explorer.shown[2],
                 Format.toString("shift-down selected % paths, focused row %, selected entry %, expected %",
                                 selectedCount,
                                 explorer.list.focusIndex,
                                 explorer.selected,
                                 explorer.shown[2]))
    host.keyPress(.Up, .Shift)
    Swag.require(explorer.selectionPaths().count == 2 and explorer.selected == explorer.shown[1])

    explorer.setMode(.Medium)
    explorer.grid.select(0)
    explorer.focusContent()
    for 2
    {
        host.keyPress(.Right, .Shift)
    }

    Swag.require(explorer.selectionPaths().count == 3 and explorer.selected == explorer.shown[2])
    host.keyPress(.Left, .Shift)
    Swag.require(explorer.selectionPaths().count == 2 and explorer.selected == explorer.shown[1])

    // Control takes files in and out one by one; the paths follow the listing, and the current
    // file falls back to the one chosen before.
    explorer.grid.select(3)
    explorer.grid.select(0, .Control)
    explorer.grid.select(2, .Control)
    let paths = explorer.selectionPaths()
    Swag.require(paths.count == 3 and explorer.selectedEntries().count == 3)
    for path, slot in paths
    {
        Swag.require(path == explorer.entries[explorer.shown[slot == 0 ? 0 : slot + 1]].path)
    }

    explorer.grid.select(2, .Control)
    Swag.require(explorer.selected == explorer.shown[0] and explorer.selectionPaths().count == 2)
    explorer.grid.select(1)
    Swag.require(explorer.selected == explorer.shown[1] and explorer.selectionPaths().count == 1)
}

// Popups from a grid cell belong above the workspace's focus outline.
#test
{
    var host: Gui.Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let button = IconButton.createQuiet(workspace.primary)
    let sheet  = OptionSheet.View.create(button, func(_) {}, owner: workspace.primary)
    let menu   = MenuCtrl.createPopup(button)
    Swag.require(sheet.parent == ref host.surfaceWnd and sheet.owner == workspace.primary)
    Swag.require(menu.parent == ref host.surfaceWnd and menu.owner == button)
}
