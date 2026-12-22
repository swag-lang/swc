#global private

using Core, Gui, Viewers.DiskUsage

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
    host.app.sigFrame += func|ref volume|(app)
    {
        for surface in app.surfaces where not surface.isHidden
        {
            if surface.view() is FormDlg as dialog
            {
                let choice = expect cast(*ComboBox, dialog.form.rows[0].field)
                Swag.require(choice.items.count > 0)
                let index = cast(u32, choice.items.count - 1)
                choice.setSelectedIndex(index, notify: false)
                volume = choice.items[index]!.name.text
                Swag.require(dialog.closeWithResult(Dialog.BtnOk))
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

    let token = Format.toString("--paths=%", root)
    Swag.require(window.runWindowCommand("scope.location.openFixture", [token.toString()]))
    Swag.require(window.isLocationViewer() and not window.isExploring())
    let view = unwrap window.locationView.view
    Swag.require(view.id == "scope.testLocation" and window.locationRequest.paths[0] == root)
    Swag.require(window.runCommand(ViewerCommands.ReturnToExplorer))
    Swag.require(window.isExploring() and explorer.modeChoice == .Details)

    host.app.sigFrame += func|host = ref host, root = root.toString()|(app)
    {
        for surface in app.surfaces where not surface.isHidden
        {
            if surface.view() is FormDlg as dialog
            {
                host.clickWnd(unwrap dialog.childById("scope.location.inputFolders"))
                return
            }

            if surface.view() is EditDlg as dialog
            {
                Swag.require(dialog.text() == root)
                Swag.require(dialog.closeWithResult(Dialog.BtnOk))
                return
            }
        }
    }

    Swag.require(window.runWindowCommand("scope.location.chooseFixture", []))
    host.app.sigFrame.clear()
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
    var host: Testing.HeadlessHost
    host.setup(960, 660)
    shipFrame(ref host)
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let token  = Format.toString("--paths=%", root)
    Swag.require(window.runWindowCommand("scope.location.openDiskusage", [token.toString()]))
    Swag.require(window.locationView.view is Panel)
    let panel  = assume cast(*Panel, window.locationView.view)
    let finish = Time.monotonicMicroseconds() + 10_000_000
    while not panel.projected.ready or panel.state != .Complete
    {
        host.pump()
        Swag.require(Time.monotonicMicroseconds() < finish)
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(panel.projected.root.bytes == 18)
    Swag.require(panel.projected.root.files == 3)
    Swag.require(panel.projected.types.count == 2)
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

    func clickMap(host: *Testing.HeadlessHost, map: *Map, position: Math.Point)
    {
        let surface = unwrap map.surface
        var screen  = map.localToSurface(position)
        surface.surfaceToScreen(ref screen)
        host.click(screen)
    }

    clickMap(ref host, panel.map, title.center())
    Swag.require(panel.hasSelection and panel.selected.name == "nested")
    clickMap(ref host, panel.map, binaryFile.center())
    Swag.require(panel.hasSelection and panel.selected.name == "c.bin")

    host.keyPress(.F, .Control)
    Swag.require(panel.filter.isLocallyVisible())
    panel.filter.setText("nested")
    host.keyPress(.Escape)
    Swag.require(not panel.filter.isLocallyVisible() and panel.query.text.isEmpty())
    panel.resultsMode.setSelectedIndex(1)
    host.pump()
    Swag.require(panel.query.mode == .Largest)
    panel.resultsMode.setSelectedIndex(0)
    host.pump()
    Swag.require(panel.query.mode == .Tree)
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
    clickMap(ref host, panel.map, radialFolder)
    Swag.require(panel.selected.name == "nested")
    clickMap(ref host, panel.map, radialGap)
    Swag.require(panel.selected.name == "nested")
    clickMap(ref host, panel.map, radialFile)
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
    clickMap(ref host, panel.map, flameFolder.center())
    Swag.require(panel.selected.name == "nested")
    clickMap(ref host, panel.map, flameFile.center())
    Swag.require(panel.selected.name == "c.bin")

    panel.refresh()
    let nested = Path.combine(root, "nested")
    let next   = Format.toString("--paths=%", nested)
    Swag.require(window.runWindowCommand("scope.location.openDiskusage", [next.toString()]))
    while not window.isLocationViewer() or window.locationRequest.paths[0] != nested
    {
        host.pump()
        host.fireTimer(window.startupTimer)
        Swag.require(Time.monotonicMicroseconds() < finish)
        Threading.Thread.sleep(1_ms)
    }

    window.closeFile()
    while window.locationView.view
    {
        window.continueStartup()
        host.pump()
        Swag.require(Time.monotonicMicroseconds() < finish)
        Threading.Thread.sleep(1_ms)
    }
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
    Swag.require(first.projection.map.count == MapEntryLimit)
    Swag.require(first.projection.map[1].entry.name == "large.bin")
    Swag.require(first.projection.rows.count == files)
    Swag.require(first.projection.types.count == 2)

    request.query.text = "large"
    var filtered = expect worker.run(ref request)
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
        let panel  = assume cast(*Panel, window.locationView.view)
        let finish = Time.monotonicMicroseconds() + 10_000_000
        while not panel.projected.ready or panel.state != .Complete
        {
            host.pump()
            Swag.require(Time.monotonicMicroseconds() < finish)
            Threading.Thread.sleep(1_ms)
        }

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
