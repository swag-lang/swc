#global private

using Core, Gui, Pixel, Viewers.DiskUsage

func makeUsageFixture()->String
{
    let root   = Testing.tempFilePath("scope-usage-", "")
    let nested = Path.combine(root, "nested")
    expect Directory.create(nested, recurse: true)
    expect File.writeAllText(Path.combine(root, "a.txt"), "shared")
    expect File.writeAllText(Path.combine(nested, "b.txt"), "shared")
    expect File.writeAllText(Path.combine(nested, "c.bin"), "unique")
    return root
}

func scanFixture(paths: [..] const String)->Model
{
    var worker: Worker
    worker.disableCache = true
    worker.paths.add(paths)
    var request = WorkRequest{reset: true, scan: true}
    var result  = expect worker.run(ref request)
    request.reset = false
    while result.hasMore
    {
        result = expect worker.run(ref request)
    }

    return #move worker.model
}

func settleUsageResults(host: *Testing.HeadlessHost, panel: *Panel)
{
    Threading.waitUntil("the usage worker to end", func|host, panel|()->bool
    {
        host.pump()
        return not panel.work.started
    })
}

// Delivers usage work until the whole scan is projected.
func settleUsageScan(host: *Testing.HeadlessHost, panel: *Panel)
{
    Threading.waitUntil("the usage scan to complete", func|host, panel|()->bool
    {
        host.pump()
        return panel.projected.ready and panel.state == .Complete
    })
}

// Overlapping roots contribute once and the file totals are also available at their parent.
#test
{
    let root = makeUsageFixture()
    defer discard catch Directory.delete(root, recurse: true)
    let nested = Path.combine(root, "nested")
    let other  = Testing.tempFilePath("scope-usage-other-", "")
    expect Directory.create(other)
    defer discard catch Directory.delete(other, recurse: true)
    expect File.writeAllText(Path.combine(other, "d.bin"), "test")

    let model = scanFixture([nested, root, other])
    Swag.require(model.failures == 0)
    Swag.require(model.entries[0].children.count == 2)
    Swag.require(model.entries[0].bytes == 22)
    Swag.require(model.entries[0].files == 4)
    for entry in model.entries where entry.path == nested
    {
        Swag.require(entry.bytes == 12 and entry.files == 2)
    }

    let absent = scanFixture([Path.combine(root, "missing")])
    Swag.require(absent.failures == 1 and absent.entries[0].files == 0)
    Swag.require(not absent.entries[1].failure.isEmpty())
}

// Equal sizes are candidates. Only equal content is grouped, and a changed file is skipped.
#test
{
    let root = makeUsageFixture()
    defer discard catch Directory.delete(root, recurse: true)
    let model = scanFixture([root])
    var candidates: Array!{DuplicateCandidate}
    for entry, index in model.entries where not entry.directory
    {
        candidates.add({cast(u32, index), entry.path, expect File.version(entry.path)})
    }

    let report = expect findDuplicates(candidates.toSlice())
    Swag.require(report.groups.count == 1 and report.groups[0].entries.count == 2)
    Swag.require(report.skipped == 0)
    let a = Path.combine(root, "a.txt")
    expect File.writeAllText(a, "different")
    let changed = expect findDuplicates(candidates.toSlice())
    Swag.require(changed.groups.isEmpty() and changed.skipped == 1)
}

func createTestLocation(parent: *Wnd, paths: [..] const String)->Viewer.LocationView
{
    let label = Label.create(parent, paths[0], {}, "scope.testLocation")
    label.dockStyle = .Center
    return {view: label}
}

// A location viewer can open a whole volume from home and can also preserve an Explorer listing.
#test
{
    let root = makeUsageFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var registry        = createViewerPluginRegistry()
    let fileViewerCount = registry.plugins.count
    expect registry.register(Viewer.LocationPlugin{key: "fixture",
                                                   name: func()->string => "Fixture Viewer",
                                                   openName: func()->string => "Open Fixture Viewer",
                                                   chooseName: func()->string => "Choose Fixture Locations…",
                                                   create: ref createTestLocation,
                                                   icon: .Folder})
    Swag.require(registry.plugins.count == fileViewerCount and registry.locations.count == 2)

    var host: Testing.HeadlessHost
    host.setup(960, 660)
    defer host.shutdown()
    shipFrame(ref host)
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, #move registry)

    // Use the fixture viewer so choosing a real volume does not start a system-wide scan.
    var volume: String
    host.app.sigFrame += func|host = ref host, ref volume|(app)
    {
        for surface in app.surfaces where not surface.isHidden
        {
            if surface.view() is FormDlg as dialog
            {
                Swag.require(volume.isEmpty(), "Enter did not confirm the volume picker")
                Swag.require(dialog.position.width < 520)
                let field = dialog.form.rows[0].field
                if field is ListCtrl as list
                {
                    let index = list.lineCount() - 1
                    list.selectLine(index)
                    list.setFocusedIndex(index)
                    volume = list.lineAt(index)!.items[0]!.name.text
                }
                else
                {
                    let name = expect cast(*Label, field)
                    volume = name.text()
                }

                host.keyPress(.Return)
                return
            }
        }
    }

    Swag.require(not window.isExploring())
    Swag.require(window.runWindowCommand("scope.location.chooseFixture", []))
    host.app.sigFrame.clear()
    Swag.require(not volume.isEmpty() and window.isLocationViewer())
    let expectedVolume = expect Path.absolute(volume)
    Swag.require(Path.equals(window.locationRequest.paths[0], expectedVolume))
    window.closeFile()

    window.openExplorer(root)
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)

    let token = Format.toString("paths: %", root)
    Swag.require(window.runWindowCommand("scope.location.openFixture", [token.toString()]))
    Swag.require(window.isLocationViewer() and not window.isExploring())
    let view = unwrap window.locationView.view
    Swag.require(view.id == "scope.testLocation" and window.locationRequest.paths[0] == root)
    Swag.require(window.runCommand(ViewerCommands.ReturnToExplorer))
    Swag.require(window.isExploring() and explorer.modeChoice == .Details)

    Swag.require(window.runWindowCommand("scope.location.openFixture", []))
    Swag.require(window.locationView.view == view and window.isLocationViewer())

    Swag.require(window.runCommand(ViewerCommands.ReturnToExplorer))
    completeExplorer(ref host, explorer)
    window.togglePinnedFolder(root)
    Swag.require(window.runCommand(ViewerCommands.Places))
    let places = unwrap explorer.placesPage
    completeHomeFolders(ref host, places)
    Swag.require(explorer.showingPlaces() and places.places[0].folder == root)
    Swag.require(not explorer.scroll.isLocallyVisible() and not explorer.modeMenu.isLocallyVisible())

    var point = places.localToSurface(places.placeRect(0).center())
    host.surface.surfaceToScreen(ref point)
    host.clickPopupMenuItemWhenShown("scope.location.openFixture")
    host.click(point, .Right)
    Swag.require(host.autoHandled and window.locationView.view == view and window.isLocationViewer())
    Swag.require(Path.equals(window.locationRequest.paths[0], root))

    Swag.require(window.runCommand(ViewerCommands.ReturnToExplorer))
    Swag.require(window.isExploring() and explorer.showingPlaces())
    host.click(point)
    Swag.require(explorer.showingPlaces())
    host.doubleClick(point)
    completeExplorer(ref host, explorer)
    Swag.require(not explorer.showingPlaces() and Path.equals(explorer.listing.path, root))
    explorer.goBack()
    Swag.require(explorer.showingPlaces())
    explorer.goForward()
    completeExplorer(ref host, explorer)
    Swag.require(not explorer.showingPlaces() and Path.equals(explorer.listing.path, root))
    window.closeFile()
    Swag.require(not window.locationView.view)
}

// A real registered viewer presents the totals calculated by its worker.
#test
{
    let root = makeUsageFixture()
    defer discard catch Directory.delete(root, recurse: true)
    expect File.writeAllText(Path.combine(root, "README"), "")
    var host: Testing.HeadlessHost
    host.setup(960, 660)
    shipFrame(ref host)
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let token  = Format.toString("paths: %", root)
    Swag.require(window.runWindowCommand("scope.location.openDiskusage", [token.toString()]))
    Swag.require(window.locationView.view is Panel)
    let panel = assume cast(*Panel, window.locationView.view)
    panel.sendCommandEvent("scope.diskUsage.pauseDiskScan")
    panel.resultsMode.setSelectedIndex(2)
    Swag.require(panel.query.mode == .Duplicates and panel.state == .Paused and panel.filesList.lineCount() == 0)
    settleUsageResults(ref host, panel)
    Swag.require(panel.projected.mode == .Duplicates and panel.projected.duplicatesReady)
    panel.sendCommandEvent("scope.diskUsage.pauseDiskScan")
    Threading.waitUntil("the duplicates of the whole scan", func|host = ref host, panel|()->bool
    {
        host.pump()
        return panel.state == .Complete and panel.projected.duplicatesReady
    })

    panel.resultsMode.setSelectedIndex(0)
    settleUsageResults(ref host, panel)

    Swag.require(panel.projected.root.bytes == 18)
    Swag.require(panel.projected.root.files == 4)
    Swag.require(panel.projected.types.count == 3)
    Swag.require(panel.folderScan and not panel.volumeMetadata)

    panel.typesList.header.sigColumnClicked.call(panel.typesList.header, 2_u32)
    settleUsageResults(ref host, panel)
    Swag.require(panel.projected.types[0].name == ".txt")
    panel.typesList.header.sigColumnClicked.call(panel.typesList.header, 2_u32)
    settleUsageResults(ref host, panel)
    Swag.require(panel.projected.types.back().name == ".txt")

    panel.projected.omittedRows = 12_345
    panel.projected.failures    = 2
    panel.refreshReadings()
    let unreadable = Format.toString(texts().ui_Partial, "2")
    let omitted    = Format.toString(texts().ui_OmittedRows, "12 345")
    Swag.require(Utf8.contains(panel.status.text(), unreadable.toString()))
    Swag.require(not Utf8.contains(panel.status.text(), "12 345"))
    Swag.require(Utf8.contains(panel.status.toolTip, omitted.toString()))
    panel.projected.omittedRows = 0
    panel.projected.failures    = 0
    panel.refreshReadings()
    let names = window.lens.commandNames()
    for report in Lens.HandleReport.audit(CommandLine.argumentViews(names.toSlice()).toSlice())
    {
        Swag.require(report.hasShort and report.shared.isEmpty(), report.name)
    }

    var missing: String
    for info in window.lens.commandInfos() where info.description.isEmpty() or info.description == info.title
    {
        missing += info.name.toString()
        missing += " "
    }

    Swag.require(missing.isEmpty(), missing)
    discard host.render(ref host.surfaceWnd)
    Swag.require(panel.status.surfaceRect().y >= panel.typesList.surfaceRect().bottom())
    Swag.require(not panel.clearType.isLocallyVisible())
    var title, textFile, binaryFile: Math.Rectangle
    for tile in panel.map.tiles
    {
        let entry = ref panel.projected.map[tile.entry].entry
        switch entry.name.toString()
        {
        case "nested": title = tile.headingRect
        case "b.txt":  textFile = tile.rect
        case "c.bin":  binaryFile = tile.rect
        }
    }

    Swag.require(not title.isEmpty() and not textFile.isEmpty() and not binaryFile.isEmpty())
    Swag.require(title.x == Math.min(textFile.x, binaryFile.x))
    Swag.require(title.right() == Math.max(textFile.right(), binaryFile.right()))
    Swag.require(title.bottom() == Math.min(textFile.y, binaryFile.y))
    let gap = textFile.y == binaryFile.y ?
              Math.max(textFile.x, binaryFile.x) - Math.min(textFile.right(), binaryFile.right()) :
              Math.max(textFile.y, binaryFile.y) - Math.min(textFile.bottom(), binaryFile.bottom())
    Swag.require(gap == 4)

    func clickIn(host: *Testing.HeadlessHost, wnd: *Wnd, position: Math.Point)
    {
        let surface = unwrap wnd.surface
        var screen  = wnd.localToSurface(position)
        surface.surfaceToScreen(ref screen)
        host.click(screen)
    }

    clickIn(ref host, panel.map, title.center())
    Swag.require(panel.hasSelection and panel.selected.name == "nested")
    clickIn(ref host, panel.map, binaryFile.center())
    Swag.require(panel.hasSelection and panel.selected.name == "c.bin")
    let binaryType = unwrap panel.projected.typeIndex.tryFind(String.from(".bin"))
    Swag.require(not panel.typesList.isLineSelected(binaryType.value))
    Swag.require(not panel.clearType.isLocallyVisible())

    let textType = unwrap panel.projected.typeIndex.tryFind(String.from(".txt"))
    let typeCell = panel.typesList.cellTextRect(textType.value, 0)
    clickIn(ref host, panel.typesList.listView, typeCell.center())
    settleUsageResults(ref host, panel)
    Swag.require(panel.query.hasTypeFilter and panel.query.typeFilter == ".txt")
    Swag.require(panel.clearType.isLocallyVisible())
    Swag.require(panel.projected.rows.count == 4)
    Swag.require(panel.projected.rows[2].entry.name == "b.txt" and panel.projected.rows[2].depth == 2)
    Swag.require(panel.projected.rows[1].entry.directory and panel.projected.rows[1].expanded)
    Swag.require(not panel.hasSelection)

    host.keyPress(.F, .Control)
    Swag.require(panel.filter.isLocallyVisible())
    panel.filter.setText("nested")
    host.keyPress(.Escape)
    Swag.require(not panel.filter.isLocallyVisible() and panel.query.text.isEmpty())
    panel.resultsMode.setSelectedIndex(1)
    settleUsageResults(ref host, panel)
    Swag.require(panel.query.mode == .Largest)
    Swag.require(panel.projected.rows.count == 2 and panel.projected.rows[0].depth == 0)

    panel.resultsMode.setSelectedIndex(2)
    settleUsageResults(ref host, panel)
    Swag.require(panel.projected.mode == .Duplicates and panel.projected.duplicatesReady)
    Swag.require(panel.projected.duplicateGroups == 1 and panel.projected.rows.count == 2)
    Swag.require(panel.projected.rows[0].group == 1 and panel.projected.rows[1].group == 1)

    panel.resultsMode.setSelectedIndex(0)
    settleUsageResults(ref host, panel)
    Swag.require(panel.query.mode == .Tree)
    discard host.render(ref host.surfaceWnd)
    Swag.require(panel.clearType.isEnabled())
    var clearPoint = panel.clearType.surfaceRect().center()
    panel.clearType.surface!.surfaceToScreen(ref clearPoint)
    Swag.require(host.mouseTargetAt(clearPoint) == panel.clearType)
    host.clickWnd(panel.clearType)
    settleUsageResults(ref host, panel)
    Swag.require(not panel.query.hasTypeFilter and not panel.clearType.isLocallyVisible())
    Swag.require(panel.projected.rows.count > 2 and panel.projected.rows[1].entry.directory)

    let withoutExtension = expect window.lens.runCommand(FilterTypeAction, ["extension: "])
    Swag.require(withoutExtension.status == .Completed)
    settleUsageResults(ref host, panel)
    Swag.require(panel.query.hasTypeFilter and panel.query.typeFilter.isEmpty())
    Swag.require(panel.projected.rows.count == 2 and panel.projected.rows[1].entry.name == "README")
    window.sendCommandEvent("scope.diskUsage.clearDiskTypeFilter")
    settleUsageResults(ref host, panel)

    panel.metric.setSelectedIndex(1)
    host.pump()
    Swag.require(panel.query.allocated)
    panel.metric.setSelectedIndex(0)
    host.pump()
    Swag.require(not panel.query.allocated)

    window.sendCommandEvent("scope.diskUsage.showDiskSunburst")
    host.pump()
    Swag.require(panel.map.mode == .Sunburst)
    discard host.render(ref host.surfaceWnd)
    var radialFolder, radialFile, radialGap: Math.Point
    for sector in panel.map.sectors
    {
        let entry  = ref panel.projected.map[sector.entry].entry
        let angle  = (sector.first + sector.last) / 2
        let radius = (sector.inner + sector.outer) / 2
        let center = panel.map.bands.center
        switch entry.name.toString()
        {
        case "nested": radialFolder = {center.x + Math.sin(angle) * radius, center.y - Math.cos(angle) * radius}

        case "c.bin": radialFile = {center.x + Math.sin(angle) * radius, center.y - Math.cos(angle) * radius}
            radialGap = {center.x + Math.sin(angle) * (sector.inner - 2), center.y - Math.cos(angle) * (sector.inner - 2)}
        }
    }

    Swag.require(radialFolder != Math.Point{} and radialFile != Math.Point{})
    clickIn(ref host, panel.map, radialFolder)
    Swag.require(panel.selected.name == "nested")
    clickIn(ref host, panel.map, radialGap)
    Swag.require(panel.selected.name == "nested")
    clickIn(ref host, panel.map, radialFile)
    Swag.require(panel.selected.name == "c.bin")

    window.sendCommandEvent("scope.diskUsage.showDiskFlameGraph")
    host.pump()
    Swag.require(panel.map.mode == .Flame)
    discard host.render(ref host.surfaceWnd)
    var flameFolder, flameFile: Math.Rectangle
    for tile in panel.map.tiles
    {
        let entry = ref panel.projected.map[tile.entry].entry
        switch entry.name.toString()
        {
        case "nested": flameFolder = tile.rect
        case "c.bin":  flameFile = tile.rect
        }
    }

    Swag.require(not flameFolder.isEmpty() and not flameFile.isEmpty())
    Swag.require(flameFolder.y - flameFile.bottom() == 4)
    Swag.require(flameFolder.x <= flameFile.x and flameFolder.right() >= flameFile.right())
    let chart = panel.map.clientRect()
    Swag.require(flameFile.y - chart.y == 8 and chart.bottom() - flameFolder.bottom() == 8)
    Swag.require(flameFolder.height > flameFile.height)
    let labelFont = panel.theme().createDefaultFont(11)
    let scale     = panel.map.deviceScale()
    let caption   = flameCaption("saison-hiver-2024.zip", labelFont, 58, scale, true)
    Swag.require(Utf8.startsWith(caption, "sai") and
                 Utf8.contains(caption, "…") and
                 Utf8.endsWith(caption, ".zip"))
    let narrow = flameCaption("saison-hiver-2024.zip", labelFont, 26, scale, true)
    Swag.require(Utf8.startsWith(narrow, "sa") and Utf8.endsWith(narrow, "…"))
    clickIn(ref host, panel.map, flameFolder.center())
    Swag.require(panel.selected.name == "nested")
    clickIn(ref host, panel.map, flameFile.center())
    Swag.require(panel.selected.name == "c.bin")

    panel.refresh()
    var nested = Path.combine(root, "nested")
    let next   = Format.toString("paths: %", nested)
    Swag.require(window.runWindowCommand("scope.location.openDiskusage", [next.toString()]))
    Threading.waitUntil("the nested folder to be analyzed", func|host = ref host, window, ref nested|()->bool
    {
        host.pump()
        if window.startupTimer
        {
            host.fireTimer(window.startupTimer)
        }

        return window.isLocationViewer() and window.locationRequest.paths[0] == nested
    })

    window.closeFile()
    Threading.waitUntil("the usage view to close", func|host = ref host, window|()->bool
    {
        window.continueStartup()
        host.pump()
        return window.locationView.view == null
    })
}

// The tree folds from its marks in one click, its columns take the widths the reader drags, and the
// map lights one entry at a time, names it in full and offers the menu of its kind.
#test
{
    let root = makeUsageFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    host.setup(1_100, 760)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    let workspace = ViewerWorkspace.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let window    = workspace.primary
    Swag.require(window.openLocationViewer("diskusage", [root]))
    let panel = assume cast(*Panel, window.locationView.view)
    settleUsageScan(ref host, panel)

    discard host.render(ref host.surfaceWnd)

    func screenPoint(wnd: *Wnd, position: Math.Point)->Math.Point
    {
        var result = wnd.localToSurface(position)
        wnd.surface!.surfaceToScreen(ref result)
        return result
    }

    func rowNamed(panel: *Panel, name: string)->u32
    {
        for row, index in panel.projected.rows where row.entry.name == name
        {
            return cast(u32, index)
        }

        return NoEntry
    }

    // The action buttons keep their own height in the taller strip that carries the total.
    Swag.require(panel.refreshButton.position.height == Viewer.ReadingCellSize)
    Swag.require(panel.refreshButton.position.vertCenter() == panel.refreshButton.parent!.clientRect().vertCenter())
    Swag.require(panel.mapButton.position.width >= panel.mapButton.itf.measureContent({}).x)

    // One click on the mark folds the folder and leaves the selection alone.
    let list   = panel.filesList
    let folder = rowNamed(panel, "nested")
    Swag.require(folder != NoEntry and panel.projected.rows[folder].expandable)
    let expanded = panel.projected.rows[folder].expanded
    let cell     = list.cellTextRect(folder, 0)
    let mark     = Math.Point{cell.x - list.iconSize - list.header.itemPadding - panel.themeMetrics().list_ExpandSize, cell.vertCenter()}
    host.click(screenPoint(list.listView, mark))
    settleUsageResults(ref host, panel)
    Swag.require(panel.projected.rows[rowNamed(panel, "nested")].expanded != expanded)
    Swag.require(not panel.hasSelection)
    host.click(screenPoint(list.listView, mark))
    settleUsageResults(ref host, panel)
    Swag.require(panel.projected.rows[rowNamed(panel, "nested")].expanded == expanded)

    // A dragged separator keeps the width it was given, the first column's included.
    let header = list.header
    let width  = header.itemWidthAt(0)
    let edge   = Math.Point{header.itemViewPositionForColumn(0) + width + 1, header.clientRect().vertCenter()}
    host.drag(screenPoint(header, edge), screenPoint(header, edge - Math.Point{90, 0}))
    window.applyLayout()
    Swag.require(Math.abs(header.itemWidthAt(0) - (width - 90)) <= 1, Format.toString("%", header.itemWidthAt(0)))

    // Between two files of a folder, the pointer lights one or the other, never the folder.
    let map = panel.map
    var textFile, binaryFile, heading: Math.Rectangle
    for tile in map.tiles
    {
        switch panel.projected.map[tile.entry].entry.name.toString()
        {
        case "nested": heading = tile.headingRect
        case "b.txt":  textFile = tile.rect
        case "c.bin":  binaryFile = tile.rect
        }
    }

    let first = textFile.center()
    let last  = binaryFile.center()
    for step in 0 to 40
    {
        let part = cast(f32, step) / 40
        host.moveMouse(screenPoint(map, first + (last - first) * part))
        let node = unwrap panel.projected.entry(map.hovered)
        Swag.require(node.name == "b.txt" or node.name == "c.bin", node.name)
    }

    Swag.require(Utf8.contains(map.toolTip, Path.combine(root, "nested", "c.bin").toString()) and Utf8.contains(map.toolTip, "%"))
    host.moveMouse(screenPoint(map, heading.center()))
    Swag.require((unwrap panel.projected.entry(map.hovered)).name == "nested")

    // The folder of the map and of the tree offers what the Explorer offers, less the analysis.
    var chosen: bool
    host.app.sigFrame += func|host = ref host, ref chosen|(_)
    {
        if let menu = host.capturedPopupMenu() where not chosen
        {
            Swag.require(menu.items[0]!.id == TabCommands.OpenItem)
            for item in menu.items
            {
                Swag.require(item!.id != "scope.location.openDiskusage" and item.id != ViewerCommands.OpenPlace)
            }

            chosen = true
            Swag.require(host.clickPopupMenuItem(ViewerCommands.CopyLocation))
        }
    }

    host.click(screenPoint(map, heading.center()), .Right)
    host.app.sigFrame.clear()
    Swag.require(chosen and panel.selected.name == "nested")

    chosen = false
    host.app.sigFrame += func|host = ref host, panel, ref chosen|(_)
    {
        if let menu = host.capturedPopupMenu() where not chosen
        {
            chosen = true
            let metrics = panel.themeMetrics()
            let anchor  = panel.mapButton.surfaceRect()
            let first   = menu.localToSurface(Math.Point{0, menu.items[0]!.pos})
            Swag.require(first.y >= anchor.bottom() + metrics.menuPopup_AnchorGap and
                         first.y <= anchor.bottom() + metrics.menuPopup_AnchorGap + metrics.menuPopup_Padding + metrics.menuPopup_SpaceLines)
            Swag.require(menu.items.count == 3 and menu.items[0]!.checked)
            Swag.require(host.clickPopupMenuItem("scope.diskUsage.showDiskSunburst"))
        }
    }

    host.clickWnd(panel.mapButton)
    host.app.sigFrame.clear()
    host.pumpPostedEvents()
    Swag.require(chosen and panel.map.mode == .Sunburst)
}

// The folder menu keeps its analysis action below the general commands and uses the linked reader.
#test
{
    let root   = makeUsageFixture()
    let nested = Path.combine(root, "nested")
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let source = workspace.primary
    source.openExplorer(root)
    let explorer = unwrap source.explorer
    completeExplorer(ref host, explorer)

    func analyzeFolder(host: *Testing.HeadlessHost, explorer: *Explorer, path: string)
    {
        const Analyze = "scope.location.openDiskusage"
        var chosen: bool
        host.app.sigFrame += func|host, ref chosen|(_)
        {
            if let menu = host.capturedPopupMenu() where not chosen
            {
                Swag.require(menu.items.count >= 4)
                let last = menu.items.count - 1
                Swag.require(menu.items[last]!.id == Analyze)
                Swag.require(menu.items[last - 1]!.separator)
                Swag.require(menu.items[last - 2]!.id == ViewerCommands.PinFolder)
                Swag.require(menu.items[last - 3]!.id == ViewerCommands.CopyLocation)
                chosen = true
                Swag.require(host.clickPopupMenuItem(Analyze))
            }
        }

        for id, row in explorer.shown where Path.equals(explorer.entries[id].path, path)
        {
            explorer.showEntryMenu(row, explorer.surfaceRect().center())
            break
        }

        host.app.sigFrame.clear()
        Swag.require(chosen)
    }

    func waitForAnalysis(host: *Testing.HeadlessHost, viewer: *ViewerWindow, path: string)
    {
        Threading.waitUntil("the folder to be analyzed", func|host, viewer|()->bool
        {
            host.pump()
            if viewer.startupTimer
            {
                host.fireTimer(viewer.startupTimer)
            }

            return viewer.isLocationViewer()
        })

        Swag.require(Path.equals(viewer.locationRequest.paths[0], path))
        settleUsageResults(host, assume cast(*Panel, viewer.locationView.view))
    }

    analyzeFolder(ref host, explorer, nested)
    waitForAnalysis(ref host, source, nested)
    Swag.require(source.returnFromLocationViewer())
    completeExplorer(ref host, explorer)
    Swag.require(Path.equals(explorer.requested, root))

    Swag.require(workspace.openExplorerSetup(explorers: 1))
    let scene  = unwrap workspace.scene()
    let reader = unwrap scene.views[scene.viewInCell(1)].document
    let file   = Path.combine(root, "a.txt")
    Swag.require(workspace.openLinkedExplorerFile(source, file))
    completeQueuedViewerFile(ref host, reader)
    Swag.require(Path.equals(reader.currentFile, file))

    analyzeFolder(ref host, explorer, nested)
    waitForAnalysis(ref host, reader, nested)
    Swag.require(source.isExploring() and Path.equals(explorer.requested, root))
    Swag.require(workspace.scenes.count == 1 and scene.views.count == 2 and workspace.activeDocument() == source)
    let breadcrumb = reader.paneBar.address.breadcrumb
    Swag.require(reader.paneBar.isLocallyVisible() and breadcrumb.items.back().name == "nested")
    let volume = unwrap Path.rootName(nested)
    Swag.require(reader.theme().folderGlyph(volume, 16) == reader.theme().icon(.Drive, 16))
}

// A wide directory yields a partial projection before its metadata work is exhausted.
#test
{
    let root = Testing.tempFilePath("scope-usage-wide-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    const Files = 520_u64
    for index in Files
    {
        let path = Path.combine(root, Format.toString("file-%.txt", index))
        expect File.writeAllText(path, "x")
    }

    var worker: Worker
    worker.paths.add(root)
    var request = WorkRequest{reset: true, scan: true, project: true}
    var outcome = expect worker.run(ref request)
    Swag.require(outcome.hasMore and outcome.projection.ready)
    Swag.require(outcome.projection.root.files < Files)

    request.reset = false
    while outcome.hasMore
    {
        outcome = expect worker.run(ref request)
    }

    Swag.require(outcome.projection.root.files == Files)
    Swag.require(outcome.projection.root.bytes == Files)
}

// The chart keeps its biggest entries while the filtered list and extension totals stay independent.
#test
{
    var worker: Worker
    let files = MapEntryLimit * 2 + 23
    worker.model.entries.add({parent: NoEntry, directory: true, files: files, bytes: files + 99})
    for index in files
    {
        let last = index == files - 1
        let name = last ? "large.bin" : "ordinary.txt"
        let id   = cast(u32, worker.model.entries.count)
        worker.model.entries.add({path: name, name: name, parent: 0, bytes: last ? 100 : 1,
                                  files: 1, extension: last ? ".bin" : ".txt"})
        worker.model.entries[0].children.add(id)
    }

    var request = WorkRequest{project: true, query: {mode: .Largest}}
    var first   = expect worker.run(ref request)
    Swag.require(first.resultsPending)
    let cursor = worker.largest.cursor
    request.query.mode = .Tree
    discard expect worker.run(ref request)
    Swag.require(worker.largest.cursor == cursor)
    request.query.mode = .Largest
    first = expect worker.run(ref request)
    Swag.require(not first.resultsPending)
    Swag.require(first.projection.map.count == MapEntryLimit)
    Swag.require(first.projection.map[1].entry.name == "large.bin")
    Swag.require(first.projection.rows.count == files)
    Swag.require(first.projection.types.count == 2)

    request.query.text = "large"
    var filtered = expect worker.run(ref request)
    while filtered.resultsPending
    {
        filtered = expect worker.run(ref request)
    }

    Swag.require(filtered.projection.rows.count == 1)
    Swag.require(filtered.projection.rows[0].entry.name == "large.bin")
    Swag.require(filtered.projection.map.count == MapEntryLimit)
    Swag.require(filtered.projection.types.count == 2)

    worker.model.publishFolder(0, false, {}, "Unavailable")
    filtered = expect worker.run(ref request)
    Swag.require(filtered.projection.map[0].entry.failure == "Unavailable")

    request.project = false
    let idle = expect worker.run(ref request)
    Swag.require(not idle.projection.ready)
}

// A scan contributes new size matches after the duplicate tab is reopened.
#test
{
    let root = makeUsageFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var worker: Worker
    worker.model.entries.add({parent: NoEntry, directory: true})
    worker.model.pending.add({path: root})
    worker.model.entries.add({path: Path.combine(root, "a.txt"), name: "a.txt", parent: 0, bytes: 6})
    worker.model.entries[0].children.add(1)
    var request = WorkRequest{project: true, query: {mode: .Duplicates}}
    let first   = expect worker.run(ref request)
    Swag.require(first.hasMore and first.projection.duplicateGroups == 0)

    request.query.mode = .Tree
    worker.model.entries.add({path: Path.combine(root, "nested/b.txt"), name: "b.txt", parent: 0, bytes: 6})
    worker.model.entries[0].children.add(2)
    discard expect worker.run(ref request)
    Swag.require(worker.duplicates.cursor == 2)

    request.query.mode = .Duplicates
    var resumed = expect worker.run(ref request)
    while resumed.resultsPending
    {
        resumed = expect worker.run(ref request)
    }

    Swag.require(resumed.hasMore and
                 resumed.projection.duplicateGroups == 1 and
                 resumed.projection.rows.count == 2)
}

// Closing an unfinished scan preserves its totals and resumes the remaining directories.
#test
{
    let root = makeUsageFixture()
    defer discard catch Directory.delete(root, recurse: true)
    let cache    = expect FileIndexCache.path(root)
    let progress = expect FileIndexCache.diskProgressPath(root)
    defer FileIndexCache.clearDiskProgress(root)
    defer discard catch File.delete(cache)

    scope
    {
        var closed: Worker
        closed.rootPath    = root
        closed.pendingSave = true
        expect closed.index.begin(root, allocations: true)
        Swag.require(closed.index.advanceBatch() and closed.index.scanning())
        closed.saveProgress()
    }

    Swag.require(File.exists(progress))
    var searchable: FileIndex.Index
    Swag.require(FileIndexCache.loadForSearch(ref searchable, root, preferNames: true))
    var hits: Array!{u32}
    Swag.require(searchable.scanning() and searchable.search("a.txt", ref hits) == 1)
    Swag.require(Path.equals(searchable.path(hits[0]), Path.combine(root, "a.txt")))

    var reopened: Worker
    reopened.paths.add(root)
    var request = WorkRequest{scan: true, reset: true, project: true}
    var outcome = expect reopened.run(ref request)
    Swag.require(outcome.restoring and outcome.preview.hasTotals and not outcome.projection.ready)
    Swag.require(outcome.preview.files == 1 and outcome.preview.logicalBytes == 6)
    request.reset = false
    while outcome.restoring
    {
        outcome = expect reopened.run(ref request)
    }

    Swag.require(outcome.cached and outcome.hasMore and outcome.projection.ready)
    Swag.require(outcome.projection.root.files == 1 and outcome.projection.root.bytes == 6)
    while outcome.hasMore
    {
        outcome = expect reopened.run(ref request)
    }

    Swag.require(outcome.projection.root.files == 3 and outcome.projection.root.bytes == 18)
    Swag.require(File.exists(cache) and not File.exists(progress))

    var completed: Worker
    completed.paths.add(root)
    request.reset = true
    outcome       = expect completed.run(ref request)
    Swag.require(outcome.restoring and outcome.preview.hasTotals and not outcome.projection.ready)
    Swag.require(outcome.preview.files == 3 and outcome.preview.logicalBytes == 18)
    request.reset = false
    while outcome.restoring
    {
        outcome = expect completed.run(ref request)
    }

    Swag.require(outcome.cached and outcome.projection.root.files == 3 and outcome.projection.root.bytes == 18)
}

// Journal changes update the existing totals, map and content groups.
#test
{
    let root = makeUsageFixture()
    defer discard catch Directory.delete(root, recurse: true)
    var worker: Worker
    worker.paths.add(root)
    worker.disableCache = true
    var request = WorkRequest{scan: true, reset: true, project: true, query: {mode: .Duplicates}}
    var result  = expect worker.run(ref request)
    request.reset = false
    while result.hasMore or result.resultsPending
    {
        request.scan = result.hasMore
        result       = expect worker.run(ref request)
    }

    Swag.require(result.projection.root.bytes == 18 and result.projection.duplicateGroups == 1)
    request.scan = false
    worker.live  = {}
    worker.live.volumes.add({state: LiveState.Following})
    let rootEntry = ref worker.model.entries[1]
    rootEntry.journal   = 0
    rootEntry.reference = 100
    discard worker.live.volumes[0].directories.add(100, 1)
    var fileId   = NoEntry
    var nestedId = NoEntry
    for ref entry, offset in worker.model.entries.toSlice()[2 to]
    {
        entry.journal = 0
        if entry.name == "a.txt"
        {
            entry.reference = 200
            fileId = cast(u32, offset + 2)
        }
        else if entry.name == "nested"
        {
            nestedId = cast(u32, offset + 2)
        }
    }

    Swag.require(fileId != NoEntry)

    let first         = Path.combine(root, "a.txt")
    let originalCount = worker.model.entries.count
    expect File.writeAllText(first, "edited")
    worker.live.volumes[0].changes.add({identity: 200, parentIdentity: 100})
    worker.live.apply(ref worker.model, 0, limit: 128)
    result = expect worker.run(ref request)
    while result.resultsPending
    {
        result = expect worker.run(ref request)
    }

    Swag.require(result.projection.root.bytes == 18 and result.projection.duplicateGroups == 0)
    Swag.require(worker.duplicates.cursor == originalCount and worker.model.entries.count == originalCount)

    let replacement = Path.combine(root, "another.bin")
    expect File.writeAllText(first, "longer-content")
    expect File.writeAllText(replacement, "longer-content")
    with let volume = ref worker.live.volumes[0]
    {
        .seen.clear()
        .changes.add({parentIdentity: 100, name: "a.txt"})
        .changes.add({parentIdentity: 100, name: "another.bin", namespaceChanged: true})
    }

    while not worker.live.volumes[0].changes.isEmpty()
    {
        worker.live.apply(ref worker.model, 0, limit: 128)
    }

    result = expect worker.run(ref request)
    while result.resultsPending
    {
        result = expect worker.run(ref request)
    }

    Swag.require(result.projection.root.files == 4 and result.projection.root.bytes == 40)
    Swag.require(result.projection.map[0].bytes == 40 and result.projection.duplicateGroups == 1)
    let binary = unwrap result.projection.typeIndex.tryFind(String.from(".bin"))
    Swag.require(result.projection.types[binary.value].bytes == 20)
    Swag.require(worker.model.pending.isEmpty())

    Swag.require(worker.model.entries[fileId].path == first)
    #static if not WINDOWS
    {
        // Only NTFS reads a file reference back; the removal below still needs one to match.
        worker.model.entries[fileId].reference = 200
    }

    Swag.require(worker.model.entries[fileId].reference != 0)
    expect File.delete(first)
    Swag.require(not File.exists(first))
    worker.live.volumes[0].seen.clear()
    worker.live.volumes[0].changes.add({identity: worker.model.entries[fileId].reference, parentIdentity: 100,
                                        namespaceChanged: true, previousName: true})
    worker.live.apply(ref worker.model, 0, limit: 128)
    Swag.require(worker.model.entries[fileId].removed)
    result = expect worker.run(ref request)
    Swag.require(result.projection.root.files == 3 and result.projection.root.bytes == 26)
    Swag.require(result.projection.map[0].bytes == 26 and result.projection.duplicateGroups == 0)
    Swag.require(worker.model.pending.isEmpty())

    // A folder restored without its NTFS reference is bound when its first change arrives.
    let nested = Path.combine(root, "nested")
    Swag.require(nestedId != NoEntry)
    worker.model.entries[nestedId].reference = 0
    worker.live.track(ref worker.model, nestedId, resolveDirectory: false)
    expect File.writeAllText(Path.combine(nested, "new.txt"), "added")
    with let lazyVolume = ref worker.live.volumes[0]
    {
        .seen.clear()
        discard .resolved.add(300, nested)
        .changes.add({parentIdentity: 300, name: "new.txt", namespaceChanged: true})
    }

    worker.live.apply(ref worker.model, 0, limit: 128)
    result = expect worker.run(ref request)
    Swag.require(result.projection.root.files == 4 and result.projection.root.bytes == 31)
    Swag.require(worker.model.entries[nestedId].reference == 300 and worker.live.state() == .Following)
}

#static if WINDOWS
{
    #test
    {
        let root = makeUsageFixture()
        defer discard catch Directory.delete(root, recurse: true)
        var model = scanFixture([root])
        var live: LiveScan
        live.volumes.add({state: LiveState.Following})
        var nested: u32
        for ref entry, id in model.entries.toSlice()[1 to]
        {
            entry.journal = 0
            live.track(ref model, cast(u32, id + 1))
            if entry.name == "nested"
            {
                nested = cast(u32, id + 1)
            }
        }

        Swag.require(nested and model.entries[nested].reference)
        let before        = model.entries.count
        let rootReference = model.entries[1].reference
        let identity      = model.entries[nested].reference
        let renamed       = Path.combine(root, "renamed")
        expect File.move(renamed, Path.combine(root, "nested"))
        with let volume = ref live.volumes[0]
        {
            .changes.add({identity: identity, parentIdentity: rootReference, name: "nested", namespaceChanged: true})
            .changes.add({identity: identity, parentIdentity: rootReference, name: "renamed", namespaceChanged: true})
        }

        while not live.volumes[0].changes.isEmpty()
        {
            live.apply(ref model, 0, limit: 128)
        }

        Swag.require(model.entries.count == before and model.pending.isEmpty())
        Swag.require(model.entries[nested].path == renamed and model.entries[0].bytes == 18)
        for id in model.entries[nested].children
        {
            Swag.require(Path.equals(Path.directoryName(model.entries[id].path) orelse "", renamed))
        }
    }
}

// The same partial-scan metadata is exported in both report formats.
#test
{
    let root = makeUsageFixture()
    defer discard catch Directory.delete(root, recurse: true)
    let model  = scanFixture([root])
    var report = createReport(ref model, [root], true)
    let csv    = Testing.tempFilePath("scope-usage-report-", ".csv")
    let json   = Testing.tempFilePath("scope-usage-report-", ".json")
    defer discard catch File.delete(csv)
    defer discard catch File.delete(json)

    expect saveReport(ref report, csv)
    expect saveReport(ref report, json)
    let csvText  = expect File.readAllText(csv)
    let jsonText = expect File.readAllText(json)
    Swag.require(Utf8.contains(csvText, "logical_bytes"))
    Swag.require(Utf8.contains(csvText, "a.txt"))
    Swag.require(Utf8.contains(jsonText, "logicalBytes"))
    Swag.require(Utf8.contains(jsonText, "a.txt"))
}

struct UsageFixtureFile
{
    folder, name: string
    mib: u64
}

struct UsageCapture
{
    mode:   MapMode
    light:  bool
    width:  s32
    height: s32
    file:   string
}

// Captures the real viewer on generated, sparse files when a review directory is supplied.
#test
{
    let review = Env.variable("SWAG_SCOPE_REVIEW")
    if review.isEmpty()
    {
        return
    }

    let fixture = Testing.tempFilePath("scope-usage-review-", "")
    let root    = Path.combine(fixture, "Studio")
    expect Directory.create(root, recurse: true)
    defer discard catch Directory.delete(fixture, recurse: true)

    let files: [23] UsageFixtureFile = [{folder: "Projets", name: "rushes.mov", mib: 384_u64},
                                        {"Projets", "master.mov", 172},
                                        {"Projets", "export.mp4", 148},
                                        {"Projets/Images", "habillage.psd", 108},
                                        {"Projets/Images", "assets.zip", 124},
                                        {"Projets", "mix.wav", 74},
                                        {"Projets", "proxy.mp4", 58},
                                        {"Médias", "captation.mov", 162},
                                        {"Médias", "interviews.mp4", 124},
                                        {"Médias", "ambiance.wav", 84},
                                        {"Médias", "bibliothèque.wav", 68},
                                        {"Médias", "repérages.png", 48},
                                        {"Médias", "logos.png", 28},
                                        {"Archives", "saison-2024.zip", 184},
                                        {"Archives", "sessions.zip", 92},
                                        {"Archives", "saison-2023.zip", 68},
                                        {"Archives", "décors.psd", 36},
                                        {"Sauvegardes", "studio.zip", 88},
                                        {"Sauvegardes", "snapshot.zip", 60},
                                        {"Sauvegardes", "audio.wav", 44},
                                        {"Divers", "références.psd", 32},
                                        {"Divers", "référencement.png", 26},
                                        {"Divers", "cache.bin", 18}]
    for file in files
    {
        let folder = Path.combine(root, file.folder)
        expect Directory.create(folder, recurse: true)
        var stream = expect File.openWrite(Path.combine(folder, file.name))
        expect stream.seek(.Begin, file.mib * 1024 * 1024 - 1)
        expect stream.writeAll([0_u8])
    }

    let captures: [4] UsageCapture = [{mode: .Treemap, light: false, width: 1360, height: 820, file: "01-carte-espace-encre.png"},
                                      {.Treemap, true, 1120, 760, "02-carte-espace-papier.png"},
                                      {.Sunburst, false, 1360, 900, "03-carte-radiale-encre.png"},
                                      {.Flame, true, 1360, 820, "04-flame-graph-papier.png"}]

    for capture in captures
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host, light: capture.light, width: capture.width, height: capture.height)
        defer host.shutdown()
        registerAppStrings(ref host.app.resources)
        expect host.app.setLanguage("fr")
        host.notify(.LanguageChanged)
        let window = workspace.primary
        Swag.require(window.openLocationViewer("diskusage", [root]))
        let panel = assume cast(*Panel, window.locationView.view)
        settleUsageScan(ref host, panel)

        for tile in panel.projected.map where tile.entry.name == "rushes.mov"
        {
            panel.selectEntry(tile.entry.id)
            break
        }

        switch #complete capture.mode
        {
        case .Sunburst: window.sendCommandEvent("scope.diskUsage.showDiskSunburst")
        case .Flame:    window.sendCommandEvent("scope.diskUsage.showDiskFlameGraph")
        case .Treemap:  break
        }

        if capture.mode == .Treemap and capture.light
        {
            discard expect window.lens.runCommand(FilterTypeAction, ["extension: .zip"])
            settleUsageResults(ref host, panel)
        }

        host.pump()
        Swag.require(panel.map.mode == capture.mode)
        let image = host.renderSettled(ref host.surfaceWnd)
        if capture.mode == .Treemap and capture.light
        {
            var found: bool
            for tile in panel.map.tiles where panel.projected.map[tile.entry].entry.name == "Divers"
            {
                found = not tile.headingRect.isEmpty()
                break
            }

            Swag.require(found)
        }

        expect image.save(Path.combine(review, capture.file))
    }
}

// A path keeps its color independently of its position in a projection.
#test
{
    let first = mapColorIndex("C:/Projects/one")
    Swag.require(first == mapColorIndex("C:/Projects/one"))
    Swag.require(first != mapColorIndex("C:/Projects/two"))
    Swag.require(mapAlternateTone("C:/Projects") != mapAlternateTone("C:/Projects/one"))
    for palette in [ThemeColors.encrePalette(), ThemeColors.papierPalette()]
    {
        var colors: ThemeColors
        colors.apply(palette)
        let parent = mapTileColor(ref colors, first, false)
        let child  = mapTileColor(ref colors, first, true)
        Swag.require(parent != child)
        Swag.require(parent.toHsl().s >= 0.75 and child.toHsl().s >= 0.75)
        Swag.require(mapLabelInk(parent, colors.text).contrastRatio(parent) >= 4.5)
        Swag.require(mapLabelInk(child, colors.softText).contrastRatio(child) >= 4.5)
    }

    #static if #os == Swag.TargetOs.Windows
    {
        Swag.require(first == mapColorIndex("c:/projects/ONE"))
    }
}

#test
{
    for palette in [ThemeColors.encrePalette(), ThemeColors.papierPalette()]
    {
        var colors: ThemeColors
        colors.apply(palette)
        for index in 6
        {
            for alternate in [false, true]
            {
                let background = mapTileColor(ref colors, cast(u32, index), alternate).adjustSaturation(-0.14)
                let paint      = mapTreemapColors(background, ref colors, true)
                Swag.require(paint.shade != paint.highlight)
                for stop in [paint.shade, paint.base, paint.highlight]
                {
                    Swag.require(paint.text.contrastRatio(stop) >= 4.5)
                    Swag.require(paint.detail.contrastRatio(stop) >= 4.5)
                }
            }
        }
    }
}
