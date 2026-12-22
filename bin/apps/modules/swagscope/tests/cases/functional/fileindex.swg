#global private

using Core, Gui, Swag, Viewers.DiskUsage

// Indexing and searching use the same commands exposed to external tools.
#test
{
    let root = Testing.tempFilePath("scope-index-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let cache = expect FileIndexCache.path(root)
    defer if cache.count
    {
        discard catch File.delete(cache)
    }

    expect File.writeAllText(Path.combine(root, "first.txt"), "one")
    expect File.writeAllText(Path.combine(root, "second.txt"), "two")

    var catalog: Commands.Catalog
    expect registerFileIndexCommands(ref catalog)
    expect catalog.run("scope.files", "scope.files.index", ["--root", root, "--refresh"])

    var status: IndexStatus
    let deadline = Time.monotonicMicroseconds() + 10_000_000
    while Time.monotonicMicroseconds() < deadline
    {
        expect catalog.run("scope.files",
                           "scope.files.indexStatus",
                           receive: func|result = ref status|(value) fail
                           {
                               deref result = try cast(IndexStatus, value)
                           })
        if not status.running
        {
            break
        }

        Threading.Thread.sleep(1_ms)
    }

    Swag.require(not status.running and status.error.isEmpty())
    Swag.require(status.entries == 3 and status.failedDirectories == 0)
    var results: SearchResults
    expect catalog.run("scope.files",
                       "scope.files.search",
                       ["--text", ".txt", "--limit", "1"],
                       receive: func|result = ref results|(value) fail
                       {
                           deref result = try cast(SearchResults, value)
                       })
    Swag.require(results.count == 2 and results.paths.count == 1)

    // Disk Usage can reuse a names-only snapshot and collect allocations on demand.
    expect File.writeAllText(Path.combine(root, "later.bin"), "later")
    var worker: Viewers.DiskUsage.Worker
    worker.paths.add(root)
    var request = WorkRequest{reset: true, scan: true}
    var outcome = expect worker.run(ref request)
    request.reset = false
    while outcome.hasMore
    {
        outcome = expect worker.run(ref request)
    }

    Swag.require(outcome.cached and worker.model.entries[0].files == 2)

    request.reset = true
    outcome       = expect worker.run(ref request)
    request.reset = false
    while outcome.hasMore
    {
        outcome = expect worker.run(ref request)
    }

    Swag.require(not outcome.cached and worker.model.entries[0].files == 3)

    // An unverifiable saved index is served while a fresh scan runs.
    expect File.writeAllText(Path.combine(root, "newest.dat"), "new")
    expect catalog.run("scope.files", "scope.files.index", ["--root", root])
    let reloadDeadline = Time.monotonicMicroseconds() + 10_000_000
    while Time.monotonicMicroseconds() < reloadDeadline
    {
        expect catalog.run("scope.files",
                           "scope.files.indexStatus",
                           receive: func|result = ref status|(value) fail
                           {
                               deref result = try cast(IndexStatus, value)
                           })
        if not status.running
        {
            break
        }

        Threading.Thread.sleep(1_ms)
    }

    Swag.require(not status.running and status.error.isEmpty())
    results = {}
    expect catalog.run("scope.files",
                       "scope.files.search",
                       ["--text", "newest"],
                       receive: func|result = ref results|(value) fail
                       {
                           deref result = try cast(SearchResults, value)
                       })
    Swag.require(results.count == 1)
}

// Each open realtime session holds a pause. Pending roots remain independent after resuming.
#test
{
    let scratch = Testing.tempFilePath("scope-index-pause-", "")
    let first   = Path.combine(scratch, "scope-index-Perso")
    let second  = Path.combine(scratch, "scope-index-Person")
    let nested  = Path.combine(first, "medias/camera")
    expect Directory.create(nested, recurse: true)
    expect Directory.create(second)
    defer discard catch Directory.delete(scratch, recurse: true)
    const FirstName  = "one-scope-index-fixture.txt"
    const SecondName = "two-scope-index-fixture.txt"
    const MovieName  = "scope-index-lens-tint.mp4"
    expect File.writeAllText(Path.combine(first, FirstName), "one")
    expect File.writeAllText(Path.combine(second, SecondName), "two")
    expect File.writeAllText(Path.combine(second, "scope-index-Perso"), "a file with the same name")
    expect File.writeAllText(Path.combine(nested, MovieName), "")
    expect File.writeAllText(Path.combine(second, MovieName), "")

    var host: Testing.HeadlessHost
    host.setup(480, 320)
    defer host.shutdown()
    let plugin = Viewer.Plugin{key: "realtimeFixture",
                               realtime: true,
                               create: func(host) { host.attachView(Wnd.create!{Wnd}(host.contentParent())) }}
    var firstSession, secondSession, preview: ViewerSession

    func openSession(session: *ViewerSession, plugin: *const Viewer.Plugin, parent: *Wnd, thumbnail = false)
    {
        var pluginHost = ViewerPluginHost{session: session, thumbnail: thumbnail,
                                          documentParent: parent, sidePanelParent: parent,
                                          actionParent: parent, infoParent: parent, commandParent: parent,
                                          sourceFileName: "", pluginIcon: {}, hostServices: {},
                                          sideSplitter: null, sidePaneIndex: 0, window: null}
        expect session.create(plugin, ref pluginHost)
    }

    openSession(ref preview, ref plugin, ref host.surfaceWnd, thumbnail: true)
    Swag.require(not fileIndexStatus("").paused)
    openSession(ref firstSession, ref plugin, ref host.surfaceWnd)
    openSession(ref secondSession, ref plugin, ref host.surfaceWnd)

    var catalog: Commands.Catalog
    expect registerFileIndexCommands(ref catalog)
    for folder in [first, second]
    {
        expect catalog.run("scope.files", "scope.files.index", ["--root", folder.toString(), "--refresh"])
        var status: IndexStatus
        expect catalog.run("scope.files", "scope.files.indexStatus", ["--root", folder.toString()], receive: func|result = ref status|(value) fail { deref result = try cast(IndexStatus, value) })
        Swag.require(status.paused and status.running and status.entries == 0)
    }

    firstSession.destroyWindows()
    firstSession = {}
    Swag.require(fileIndexStatus(first).paused and fileIndexStatus(first).running)
    secondSession.destroyWindows()
    secondSession = {}
    preview.destroyWindows()
    preview = {}

    let deadline = Time.monotonicMicroseconds() + 10_000_000
    while fileIndexStatus(first).running or fileIndexStatus(second).running
    {
        Swag.require(Time.monotonicMicroseconds() < deadline)
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(not fileIndexStatus("").paused)
    for folder, index in [first, second]
    {
        var results: SearchResults
        expect catalog.run("scope.files",
                           "scope.files.search",
                           ["--root", folder.toString(), "--text", ".txt"],
                           receive: func|result = ref results|(value) fail { deref result = try cast(SearchResults, value) })
        Swag.require(results.count == 1 and results.paths.count == 1)
        Swag.require(Path.equals(results.paths[0], Path.combine(folder.toString(), index == 0 ? FirstName : SecondName)))
    }

    expect startFileIndex(scratch, true)
    while fileIndexStatus(scratch).running
    {
        Swag.require(Time.monotonicMicroseconds() < deadline)
        Threading.Thread.sleep(1_ms)
    }

    let indexed = findPublishedFiles("scope-index-fixture.txt")
    var page: Array!{IndexedFile}
    indexed.readPage(0, 64, ref page)
    Swag.require(indexed.count == 2 and page.count == 2)
    var foundFirst, foundSecond: bool
    for ref hit in page
    {
        Swag.require(not hit.directory)
        foundFirst  = foundFirst or Path.equals(hit.path, Path.combine(first, FirstName))
        foundSecond = foundSecond or Path.equals(hit.path, Path.combine(second, SecondName))
    }

    Swag.require(foundFirst and foundSecond)
    indexed.readPage(1, 1, ref page)
    Swag.require(page.count == 1)

    let folder = findPublishedFiles("scope-index-perso/")
    folder.readPage(0, 1, ref page)
    Swag.require(folder.count == 5 and page.count == 1)
    Swag.require(page[0].directory and Path.equals(page[0].path, first))
    let contents = expect searchIndexedFiles("scope-index-Perso/", 16, scratch)
    Swag.require(contents.count == 5 and contents.paths.count == 5 and Path.equals(contents.paths[0], first))
    let movies = expect searchIndexedFiles("scope-index-Perso/.mp4", 16, scratch)
    Swag.require(movies.count == 1 and Path.equals(movies.paths[0], Path.combine(nested, MovieName)))
    let child = expect searchIndexedFiles("scope-index-Perso/.txt", 1, scratch)
    Swag.require(child.count == 1 and Path.equals(child.paths[0], Path.combine(first, FirstName)))
    let absolute = expect searchIndexedFiles(Format.toString("%/.txt", first), 1, scratch)
    Swag.require(absolute.count == 1 and Path.equals(absolute.paths[0], child.paths[0]))
    #static if WINDOWS
    {
        let native = findPublishedFiles("scope-index-Perso\\")
        native.readPage(0, 1, ref page)
        Swag.require(native.count == folder.count and Path.equals(page[0].path, first))
    }

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.lens.open("/scope-index-fixture.txt")
    let lensDeadline = Time.monotonicMicroseconds() + 10_000_000
    while window.fileLensSearch.load.started
    {
        Swag.require(Time.monotonicMicroseconds() < lensDeadline)
        host.pump()
        Threading.Thread.sleep(1_ms)
    }

    var displayed: bool
    for section in window.lens.results.sections where section!.label == appStrings().lens_IndexedFiles
    {
        Swag.require(section.count == 2)
        for ref entry in section.entries where entry.title == SecondName
        {
            Swag.require(entry.id == ViewerCommands.Open and
                         entry.pathDetail and
                         Path.equals(entry.detail, second))
            let fileGlyph = window.theme().fileGlyph(SecondName, false)
            Swag.require(entry.glyph.index == fileGlyph.index and entry.glyph.color == fileGlyph.color)
            displayed = true
        }
    }

    Swag.require(displayed)

    // Typing narrows the visible matches before the worker can publish a fresh answer.
    window.lens.setQuery("/one-scope-index-fixture")
    let firstMatch = unwrap window.lens.chosenEntry()
    Swag.require(window.fileLensSearch.load.started and window.lens.results.entryCount() == 1)
    Swag.require(firstMatch.title == FirstName and firstMatch.pathDetail and not firstMatch.disabled)
    Swag.require(window.lens.results.sections[0]!.count == 0)

    window.lens.setQuery("/no-such-indexed-file")
    Swag.require(window.lens.results.entryCount() == 0)
    window.lens.setQuery("/two-scope-index-fixture")
    let secondMatch = unwrap window.lens.chosenEntry()
    Swag.require(window.lens.results.entryCount() == 1 and
                 secondMatch.title == SecondName and
                 not secondMatch.disabled)

    while window.fileLensSearch.load.started
    {
        Swag.require(Time.monotonicMicroseconds() < lensDeadline)
        host.pump()
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(window.lens.results.sections[0]!.count == 1 and window.lens.chosenEntry()!.title == SecondName)

    window.lens.open("/no-such-indexed-file")
    while window.fileLensSearch.load.started
    {
        Swag.require(Time.monotonicMicroseconds() < lensDeadline)
        host.pump()
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(window.lens.results.entryCount() == 1)
    for section in window.lens.results.sections
    {
        for ref entry in section!.entries
        {
            Swag.require(entry.disabled and entry.title == appStrings().lens_NoIndexedMatches)
        }
    }

    var file = Path.combine(second, SecondName)
    window.lens.setQuery(Format.toString("/%", SecondName))
    while window.fileLensSearch.load.started
    {
        Swag.require(Time.monotonicMicroseconds() < lensDeadline)
        host.pump()
        Threading.Thread.sleep(1_ms)
    }

    var menuChecked: bool
    host.app.sigFrame += func|host = ref host, window, ref file, ref menuChecked|(_)
    {
        if menuChecked
        {
            return
        }

        let menu = host.capturedPopupMenu()
        if not menu
        {
            return
        }

        menuChecked = true
        let expected = window.createFileActionsMenu(file)
        defer expected.destroy()
        Swag.require(menu.items.count == expected.items.count)
        for item, index in menu.items
        {
            let action = unwrap expected.items[index]
            Swag.require(item!.id == action.id and item.separator == action.separator)
        }

        Swag.require(host.dismissPopupMenu())
    }

    host.keyPress(.F10, .Shift)
    host.app.sigFrame.clear()
    Swag.require(menuChecked and window.lens.isOpen())

    host.keyPress(.Return)
    host.pump()
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(window.currentFile, file) and window.currentView and not window.isExploring())

    window.lens.open(Format.toString("/scope-index-Perso/%", MovieName))
    while window.fileLensSearch.load.started
    {
        Swag.require(Time.monotonicMicroseconds() < lensDeadline)
        host.pump()
        Threading.Thread.sleep(1_ms)
    }

    let movie      = unwrap window.lens.chosenEntry()
    let movieGlyph = window.theme().fileGlyph(MovieName, false)
    Swag.require(movie.title == MovieName and
                 Path.equals(movie.detail, nested) and
                 movie.glyph.index == movieGlyph.index)
    Swag.require(movie.glyph.color == movieGlyph.color and movie.glyph.color.a != 0)

    window.lens.open("/scope-index-Perso/")
    while window.fileLensSearch.load.started
    {
        Swag.require(Time.monotonicMicroseconds() < lensDeadline)
        host.pump()
        Threading.Thread.sleep(1_ms)
    }

    let directory   = unwrap window.lens.chosenEntry()
    let folderGlyph = window.theme().fileGlyph(directory.title, true)
    Swag.require(directory.title == "scope-index-Perso" and directory.id == ViewerCommands.Explore)
    Swag.require(directory.glyph.index == folderGlyph.index and
                 directory.glyph.color == folderGlyph.color and
                 folderGlyph.color.a != 0)
    Swag.require(window.lens.results.entryCount() == 5 and window.lens.results.sections[0]!.count == 5)
    host.keyPress(.Return)
    host.pump()
    Swag.require(window.isExploring())
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(Path.equals(explorer.listing.path, first))
    window.destroy()
}

// The Lens can reach every match and go back through an overlapping indexed tree.
#test
{
    const Count = 2 * LensFilesAlone + 3
    const Query = "/scope-index-page-fixture"
    let root  = Testing.tempFilePath("scope-index-pages-", "")
    let child = Path.combine(root, "subdirectory")
    expect Directory.create(child, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    for index in Count
    {
        let folder = index % 2 ? root : child
        let name   = Format.toString("scope-index-page-fixture-%.txt", index)
        expect File.writeAllText(Path.combine(folder, name), "page")
    }

    let deadline = Time.monotonicMicroseconds() + 10_000_000
    for folder in [root, child]
    {
        expect startFileIndex(folder.toString(), true)
        while fileIndexStatus(folder.toString()).running
        {
            Swag.require(Time.monotonicMicroseconds() < deadline)
            Threading.Thread.sleep(1_ms)
        }
    }

    var host: Testing.HeadlessHost
    host.setup(800, 600)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    defer window.destroy()
    window.lens.open(Query)
    let lensDeadline = Time.monotonicMicroseconds() + 10_000_000
    while window.fileLensSearch.load.started
    {
        Swag.require(Time.monotonicMicroseconds() < lensDeadline)
        host.pump()
        Threading.Thread.sleep(1_ms)
    }

    let search = ref window.fileLensSearch
    let first  = String.from(window.lens.chosenEntry()!.title)
    var seen: HashSet!{String}
    for page in 3
    {
        let offset = page * LensFilesAlone
        for LensFilesAlone
        {
            if search.pageOffset >= offset
            {
                break
            }

            host.keyPress(.PageDown)
        }

        Swag.require(search.pageOffset == offset and not search.load.started)
        let section = unwrap window.lens.results.sections[0]
        Swag.require(section.count == Count and section.entries.count == Math.min(LensFilesAlone, Count - offset))
        for ref entry in section.entries
        {
            Swag.require(not seen.contains(entry.title))
            seen.add(entry.title)
        }
    }

    Swag.require(seen.count == Count)
    host.keyPress(.PageDown)
    Swag.require(search.pageOffset == 2 * LensFilesAlone and not search.load.started)

    for 3 * LensFilesAlone
    {
        if search.pageOffset == 0
        {
            break
        }

        host.keyPress(.PageUp)
    }

    Swag.require(search.pageOffset == 0 and not search.load.started)
    Swag.require(window.lens.results.sections[0]!.entries[0].title == first)
}
