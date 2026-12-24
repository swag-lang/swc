#global private

using Core, Gui, Pixel

func fixture(name: string)->String => scopeTestFixturePath(name, #curlocation)

internal func completeExplorer(host: *Testing.HeadlessHost, explorer: *Explorer)
{
    Threading.waitUntil("the exploration to end", func|host, explorer|()->bool
    {
        if explorer.load.started
        {
            explorer.load.task.wait()
            host.pump()
        }

        return not explorer.load.started
    })
}

// Opening the folder again before its listing lands hides and shows the page in between: the end
// of the listing still reaches it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let sample = fixture("epub/sample.epub")
    let folder = unwrap Path.directoryName(sample)
    window.openExplorer(folder)
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(explorer.entries.count > 0)
}

// Explorer dates keep the language's month names and day/month order.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")

    let now = Time.DateTime{2026, 11, 21, 15, 0, 0, 0}
    let old = Time.DateTime{2026, 11, 21, 14, 30, 0, 0}
    Swag.require(explorerFileTime(old, now, "fr") == "14:30")
    Swag.require(explorerFileTime({2026, 11, 20, 14, 30, 0, 0}, now, "fr") == "hier · 14:30")
    Swag.require(explorerFileTime({2026, 11, 17, 14, 30, 0, 0}, now, "fr") == "mar. · 14:30")
    Swag.require(explorerFileTime({2026, 11, 2, 14, 30, 0, 0}, now, "fr") == "2 nov. · 14:30")
    Swag.require(explorerFileTime({2025, 11, 20, 0, 0, 0, 0}, now, "fr") == "20 nov. 2025")
    expect host.app.setLanguage(ReferenceLanguage)
    Swag.require(explorerFileTime({2026, 11, 20, 14, 30, 0, 0}, now, "en") == "Yesterday · 14:30")
    Swag.require(explorerFileTime({2025, 12, 31, 23, 0, 0, 0}, {2026, 1, 1, 8, 0, 0, 0}, "en") == "Yesterday · 23:00")
    Swag.require(explorerFileTime({2026, 11, 2, 14, 30, 0, 0}, now, "en") == "Nov 2 · 14:30")
}

// Filesystem and ZIP locations expose the same immediate-child model, including implicit folders.
#test
{
    let folder = Testing.tempFilePath("scope-immediate-children-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)

    const Files = ["comprehensive.txt", "one.txt", "two.txt", "three.txt", "four.txt", "five.txt"]
    for name in Files
    {
        expect File.writeAllText(Path.combine(folder, name), name)
    }

    let docs = Path.combine(folder, "docs")
    expect Directory.create(docs)
    expect File.writeAllText(Path.combine(docs, "readme.txt"), "Read me.")

    var listing = expect ExplorerListing.load(folder)
    Swag.require(not listing.isArchive and listing.entries.count == Files.count + 1)
    var foundFile, foundFolder: bool
    for ref entry in listing.entries
    {
        if entry.name == "comprehensive.txt"
        {
            foundFile = true
            Swag.require(not entry.directory and entry.size > 0 and not entry.modified.isEmpty())
        }
        else if entry.name == "docs"
        {
            foundFolder = true
            Swag.require(entry.directory)
        }
    }

    Swag.require(foundFile and foundFolder)

    var archive = expect ExplorerListing.load(fixture("zip/archive.zip"))
    Swag.require(archive.isArchive)
    let roots = archive.children("")
    Swag.require(roots.count == 2)
    let documents = archive.children("docs/")
    Swag.require(documents.count == 1 and documents[0].name == "readme.txt")
    Swag.require(documents[0].path == "docs/readme.txt" and documents[0].archiveIndex != Swag.U64.Max)
    for ref entry in roots where entry.directory
    {
        let children = archive.children(entry.path)
        for ref child in children
        {
            Swag.require(Utf8.startsWith(child.path, entry.path))
        }
    }

    archive.archive.entries.clear()
    archive.archive.entries.add({path: "docs", isDirectory: true})
    archive.archive.entries.add({path: "docs/one.txt"})
    archive.archive.entries.add({path: "docs2/two.txt"})
    let explicitFolders = archive.children("")
    Swag.require(explicitFolders.count == 2 and explicitFolders[0].path == "docs/")
    Swag.require(archive.children(explicitFolders[0].path).count == 1)
}

// Listing a folder of an archive counts what each of its folders holds, as opening it would:
// whether the archive names its folders or only the files below them, in any order.
#test
{
    func requireCounts(listing: *const ExplorerListing, folder: string)->u64
    {
        var folders: u64
        for ref entry in listing.children(folder)
        {
            if not entry.directory
            {
                Swag.require(entry.archiveItems == 0)
                continue
            }

            let held = listing.children(entry.path).count
            Swag.require(entry.archiveItems == held, Format.toString("%: % counted, % held", entry.path, entry.archiveItems, held))
            folders += 1 + requireCounts(listing, entry.path)
        }

        return folders
    }

    var listing = ExplorerListing{isArchive: true}
    for path in ["a/b/c/deep.txt", "a/", "a/b", "a/one.txt", "a/b/", "empty/", "bare", "a/b/c/other.txt", "a/two",
                 "a/two/file.txt", "abc/one.txt", "root.txt", "a/late/x/y/z.txt"]
    {
        listing.archive.entries.add({path: path, isDirectory: not Utf8.endsWith(path, ".txt")})
    }

    Swag.require(requireCounts(ref listing, "") == 10)
    for ref entry in listing.children("") where entry.name == "a"
    {
        Swag.require(entry.archiveItems == 4)
    }

    for file in ["zip/archive.zip", "zip/project.zip", "tar/field-kit.tar"]
    {
        let archive = expect ExplorerListing.load(fixture(file))
        discard requireCounts(ref archive, "")
    }
}

// The files chosen together keep the order they were chosen in, each of them once.
#test
{
    var selection: ExplorerSelection
    for index in [7_u64, 3, 9, 3]
    {
        selection.add(index)
    }

    Swag.require(selection.last() == 9 and selection.contains(3) and not selection.contains(4))
    selection.remove(7)
    Swag.require(selection.last() == 9 and not selection.contains(7))
    selection.remove(9)
    selection.remove(100)
    Swag.require(selection.last() == 3 and not selection.isEmpty())
    selection.add(7)
    selection.remove(3)
    Swag.require(selection.last() == 7)
    selection.clear()
    Swag.require(selection.isEmpty() and not selection.contains(7))
}

// Opening a file directly stays simple; explicit exploration survives viewing and closing a file.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(fixture("txt/comprehensive.txt"))
    completeQueuedViewerFile(ref host, window)
    Swag.require(not window.explorerActive and window.explorer == null)
    window.exploreFolder()
    Swag.require(window.explorerActive and window.explorer != null)
    Swag.require(window.focusedWindow() == null)
    let explorer = window.explorer
    explorer.setMode(.Details)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.isLocallyVisible() and explorer.shown.count > 0)
    Swag.require(explorer.address.surfaceRect().right() <= explorer.tools.surfaceRect().x)
    window.showSearch()
    window.searchBox.setText(".txt")
    Swag.require(explorer.filter.text() == ".txt" and explorer.shown.count > 0)
    explorer.forceRefresh()
    completeExplorer(ref host, explorer)
    Swag.require(explorer.filter.text() == ".txt" and window.searchBox.text() == ".txt")
    var selected = Swag.U64.Max
    for ref entry, index in explorer.entries where entry.name == "comprehensive.txt"
    {
        selected = index
    }

    Swag.require(selected != Swag.U64.Max)
    explorer.selected = selected
    explorer.activate(selected)
    completeQueuedViewerFile(ref host, window)
    Swag.require(not explorer.isLocallyVisible() and window.currentView != null)

    Swag.require(not window.isExploring())
    Swag.require(not explorer.address.isVisible() and window.searchGroup.parent == window.searchBar)
    window.closeFile()

    // The folder comes back once the work of the viewer has ended.
    completeViewerRetirement(ref host, window)
    Swag.require(explorer.isLocallyVisible() and explorer.selected == selected and explorer.mode == .Details)
    Swag.require(explorer.filter.text() == ".txt")
    Swag.require(window.searchBox.text() == ".txt")
    Swag.require(explorer.address.isVisible() and window.searchGroup.parent == explorer.tools.parent)
    window.hideSearch()
    Swag.require(explorer.filter.text() == ".txt" and explorer.shown.count > 0)
    Swag.require(window.searchBox.text() == ".txt" and window.searchGroup.isVisible())
    Swag.require(not explorer.searchButton.showsFocusRing())
    window.closeFile()
    completeViewerClosing(ref host, window)
    Swag.require(not window.explorerActive and window.home.isLocallyVisible())
}

// An external edit updates the current folder, keeping the filter, selection and history.
#test
{
    let folder = Testing.tempFilePath("scope-folder-watch-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let kept    = Path.combine(folder, "keep.txt")
    let added   = Path.combine(folder, "new.txt")
    let renamed = Path.combine(folder, "renamed.txt")
    expect File.writeAllText(kept, "old")

    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.entries.count == 1 and explorer.watchTimer != null)
    window.showSearch()
    window.searchBox.setText(".txt")
    explorer.selected = 0

    func waitForRefresh(host: *Testing.HeadlessHost, explorer: *Explorer)
    {
        Threading.waitUntil("the folder watcher to request a refresh", func|host, explorer|()->bool
        {
            host.tickTimer(explorer.watchTimer)
            if not explorer.load.started
            {
                return false
            }

            completeExplorer(host, explorer)
            return true
        })
    }

    expect File.writeAllText(added, "new")
    expect File.writeAllText(kept, "updated text")
    waitForRefresh(ref host, explorer)
    Swag.require(explorer.entries.count == 2 and explorer.entries[0].size == 12)
    Swag.require(explorer.selected == 0 and explorer.filter.text() == ".txt")

    expect File.move(renamed, added)
    expect File.delete(kept)
    waitForRefresh(ref host, explorer)
    Swag.require(explorer.entries.count == 1 and explorer.entries[0].name == "renamed.txt")
    Swag.require(explorer.selected == Swag.U64.Max and explorer.history.entries.count == 1)

    // F5 also works when a window control outside the file listing holds focus.
    expect File.writeAllText(added, "new")
    let epoch = explorer.previewEpoch
    host.focus(window.searchBox)
    host.keyPress(.F5)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.previewEpoch != epoch and explorer.entries.count == 2)
    Swag.require(window.searchBox.text() == ".txt" and explorer.history.entries.count == 1)
    window.closeFile()
    Swag.require(explorer.watchTimer == null and window.keyShortcut(.None, .F5) == ViewerCommands.Reload)
}

// Publishing an atomic save keeps the other file's decoded thumbnail and ignores the staging file.
#test
{
    let folder = Testing.tempFilePath("scope-folder-save-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let saved    = Path.combine(folder, "a.txt")
    let neighbor = Path.combine(folder, "b.txt")
    let staging  = Path.combine(folder, ".swag-export-test.tmp")
    expect File.writeAllText(saved, "old")
    expect File.writeAllText(neighbor, "neighbor")

    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.entries.count == 2 and explorer.entries[1].name == "b.txt")

    let texture = host.app.renderer.addImage(Testing.indexedImage(8, 8))
    Swag.require(texture.isValid())
    explorer.entries[1].texture   = texture
    explorer.entries[1].attempted = true
    explorer.cached.add(1)

    // A change reloads at once, so a change the page must not answer shows as soon as it is read.
    explorer.watchDebounce = 0

    // Writes a file the page ignores and ticks the watcher until it has read past it: every change
    // made before it has then been read as well.
    func readFolderChanges(host: *Testing.HeadlessHost, explorer: *Explorer, folder: string)
    {
        var sentinel = Path.combine(folder, Format.toString(".swag-export-%.tmp", Guid64.random()))
        expect File.writeAllText(sentinel, "sentinel")
        Threading.waitUntil("the folder watcher to read its changes", func|host, explorer, ref sentinel|()->bool
        {
            host.tickTimer(explorer.watchTimer)
            completeExplorer(host, explorer)
            return Path.equals(explorer.load.ignoredChange, sentinel)
        })

        expect File.delete(sentinel)
    }

    // Ticks the watcher until the listing says what `listed` expects.
    func waitForListing(host: *Testing.HeadlessHost, explorer: *Explorer, listed: func||(*Explorer)->bool)
    {
        Threading.waitUntil("the folder watcher to publish the changes", func|host, explorer, ref listed|()->bool
        {
            host.tickTimer(explorer.watchTimer)
            completeExplorer(host, explorer)
            return listed(explorer)
        })
    }

    let originalRevision = explorer.listingRevision
    expect File.writeAllText(staging, "finished replacement")
    readFolderChanges(ref host, explorer, folder)
    Swag.require(explorer.listingRevision == originalRevision and explorer.watchRefreshAt == 0)

    expect File.move(saved, staging)
    waitForListing(ref host, explorer, func(explorer) => explorer.entries.count == 2 and explorer.entries[0].size == 20)

    Swag.require(explorer.listingRevision == originalRevision + 1 and explorer.entries.count == 2)
    Swag.require(explorer.entries[0].size == 20)
    Swag.require(explorer.entries[1].texture.isValid() and explorer.entries[1].texture.handle == texture.handle)
    Swag.require(explorer.cached.count == 1 and explorer.cached[0] == 1)

    var writer = expect File.open(saved, .Append, .Write, .ReadWrite | .Delete)
    expect writer.writeAll(" first block")
    expect writer.flush()
    readFolderChanges(ref host, explorer, folder)
    Swag.require(explorer.listingRevision == originalRevision + 1)

    // A second completed save can appear while the first writer still holds its handle.
    expect File.writeAllText(Path.combine(folder, "c.txt"), "done")
    waitForListing(ref host, explorer, func(explorer) => explorer.entries.count == 3 and explorer.entries[2].size == 4)
    Swag.require(explorer.entries[0].size == 20)

    expect writer.writeAll(" second block")
    expect writer.flush()
    readFolderChanges(ref host, explorer, folder)
    Swag.require(explorer.entries[0].size == 20)

    writer.close()
    waitForListing(ref host, explorer, func(explorer) => explorer.entries[0].size == 45)
    Swag.require(explorer.entries[1].texture.handle == texture.handle)

    // Nothing is left to publish.
    let afterClose = explorer.listingRevision
    readFolderChanges(ref host, explorer, folder)
    Swag.require(explorer.listingRevision == afterClose)
}

// A click on a packaged book or comic opens its reader rather than the archive explorer.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(unwrap Path.directoryName(fixture("epub/sample.epub")))
    let explorer = unwrap window.explorer

    const Cases: [2] string = ["epub/sample.epub", "cbz/sample.cbz"]
    for name in Cases
    {
        let path = fixture(name)
        window.openExplorer(unwrap Path.directoryName(path))
        completeExplorer(ref host, explorer)
        Swag.require(not window.viewerCaptionButton.isLocallyVisible())

        let fileName = Path.fileName(path) orelse ""
        var selected = Swag.U64.Max
        for ref entry, index in explorer.entries where entry.name == fileName
        {
            selected = index
        }

        Swag.require(selected != Swag.U64.Max)
        explorer.activate(selected)
        completeQueuedViewerFile(ref host, window)
        Swag.require(not window.isExploring() and not explorer.isLocallyVisible(), name)
        Swag.require(window.choices[window.activeChoiceIndex].key == (name == "epub/sample.epub" ? "epub" : "comic"))
        Swag.require(window.currentView == window.instances[window.activeChoiceIndex].view, name)
        window.closeFile()
        completeViewerRetirement(ref host, window)
        Swag.require(window.isExploring() and not window.viewerCaptionButton.isLocallyVisible())
    }
}

// The information sheet follows the reader from a folder to its file and back, then to another
// explored location without changing its visibility.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(unwrap Path.directoryName(fixture("txt/comprehensive.txt")))
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    window.toggleInformation()
    Swag.require(window.infoSheet.isLocallyVisible())

    var exploredInformation: String
    for ref entry, index in explorer.entries where entry.name == "comprehensive.txt"
    {
        explorer.selected = index
        window.infoSheet.clear()
        window.information.selectExplorer(explorer)
        completeInformation(ref host, window)
        window.information.describe(window.infoSheet)
        exploredInformation = window.infoSheet.text()
        explorer.activate(index)
        break
    }

    completeQueuedViewerFile(ref host, window)
    Swag.require(window.infoSheet.isLocallyVisible())
    Swag.require(Utf8.contains(window.infoSheet.text(), "comprehensive.txt"))
    Swag.require(explorer.describesFile(window.currentFile))
    completeInformation(ref host, window)
    Swag.require(window.infoSheet.text() == exploredInformation)
    window.closeFile(forExplorer: true)
    completeViewerRetirement(ref host, window)
    Swag.require(window.isExploring())
    Swag.require(window.infoSheet.isLocallyVisible())
    Swag.require(Utf8.contains(window.infoSheet.text(), "comprehensive.txt"))

    window.openExplorer(fixture("zip/archive.zip"))
    Swag.require(window.infoSheet.isLocallyVisible())
    completeExplorer(ref host, explorer)
    Swag.require(window.isExploring())
    Swag.require(window.infoSheet.isLocallyVisible())
    Swag.require(Utf8.contains(window.infoSheet.text(), "zip/archive.zip"))
    window.closeFile()
    completeViewerClosing(ref host, window)
    Swag.require(window.home.isLocallyVisible() and not window.infoSheet.isLocallyVisible())
}

// The caption chooser returns from an archive's folder page to its original book or comic reader.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    const Cases: [2] string = ["epub/sample.epub", "cbz/sample.cbz"]
    for name in Cases
    {
        if name == "cbz/sample.cbz"
        {
            host.theme.setLight()
            host.notify(.ThemeChanged)
        }

        let file   = fixture(name)
        let native = name == "epub/sample.epub" ? "epub" : "comic"
        window.openFile(file)
        completeQueuedViewerFile(ref host, window)
        Swag.require(window.choices[window.activeChoiceIndex].key == native)
        Swag.require(window.paneBar.choices.isLocallyVisible() and not window.viewerCaptionButton.isLocallyVisible())
        Swag.require(not window.paneBar.choices.isChecked)

        var archiveChoice = Swag.U32.Max
        for choice, index in window.choices where choice.key == "archive"
        {
            archiveChoice = cast(u32, index)
        }

        Swag.require(archiveChoice != Swag.U32.Max)
        window.selectViewer(archiveChoice)
        let explorer = unwrap window.explorer
        completeExplorer(ref host, explorer)
        Swag.require(window.isExploring() and explorer.listing.isArchive)
        Swag.require(window.viewerCaptionButton.isLocallyVisible())
        Swag.require(not window.viewerCaptionButton.isChecked)
        Swag.require(window.viewerCaptionButton.iconColor == window.themeColors().signature)
        window.openFile(file)
        completeQueuedViewerFile(ref host, window)
        completeExplorer(ref host, explorer)
        Swag.require(window.isExploring() and window.fileViewer(file) == "archive",
                     Format.toString("exploring %, choice %, file %, stored %",
                                     window.isExploring(),
                                     window.fileViewer(file),
                                     file,
                                     window.fileViewerChoices.isEmpty() ? "" : window.fileViewerChoices[0].file.toString()))
        window.lens.open(appStrings().lens_ViewAs)
        Swag.require(lensHasEntry(window, window.index.plugins[window.index.choices(file)[0].pluginIndex].displayName()))
        window.lens.close()

        let menu    = window.createViewerChoicesMenu()
        let choices = window.index.choices(file)
        Swag.require(menu.items.count == choices.count + 1)
        Swag.require(menu.items[0]!.id == "scope.viewer.choice.0")
        Swag.require(menu.items[1]!.separator and menu.items[2]!.id == "scope.viewer.choice.1")
        Swag.require(menu.items[0]!.name.text == Format.toString(appStrings().ui_DefaultViewerChoice,
                                                                 window.index.plugins[choices[0].pluginIndex].displayName()))
        menu.destroyNow()

        host.clickPopupMenuItemWhenShown("scope.viewer.choice.0")
        window.viewerCaptionButton.sigPressed.call(cast(*Button, window.viewerCaptionButton))
        completeQueuedViewerFile(ref host, window)
        Swag.require(not window.isExploring() and window.choices[window.activeChoiceIndex].key == native)
        Swag.require(not window.paneBar.choices.isChecked)
        Swag.require(window.fileViewer(file) == "")
        window.closeFile()
        host.pump()
    }

    window.openExplorer(fixture("zip/archive.zip"))
    completeExplorer(ref host, unwrap window.explorer)
    Swag.require(window.viewerCaptionButton.isLocallyVisible() and not window.viewerCaptionButton.isChecked)
}

// A later location wins even when the preceding enumeration has not returned yet.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(unwrap Path.directoryName(fixture("txt/comprehensive.txt")))
    let explorer = unwrap window.explorer
    explorer.setMode(.Names)
    explorer.navigate(fixture("zip/archive.zip"))
    completeExplorer(ref host, explorer)
    Swag.require(explorer.listing.isArchive and explorer.listing.path == (expect Path.absolute(fixture("zip/archive.zip"))))
    explorer.goBack()
    completeExplorer(ref host, explorer)
    Swag.require(not explorer.listing.isArchive)
}

// The day the archive page measures its dates from: its member dates must not depend on the run.
internal const ArchiveToday = Time.DateTime{2026, 11, 21, 15, 0, 0, 0}

// An archive is a page: its folders and members as quiet rows with their dates, "Extract All…" on
// the title's line, and the chosen member in the sheet with Open and "Extract…".
// Pins [[g_ExplorerClock]]; the caller restores it.
internal func archivePage(host: *Testing.HeadlessHost, light: bool)->*ViewerWindow
{
    g_ExplorerClock = ArchiveToday
    host.setup(1280, 800)
    host.surface.updateFlags(SurfaceFlags.StandardWindow | SurfaceFlags.NoShadow)
    if light
    {
        host.theme.setLight()
    }
    else
    {
        host.theme.setDark()
    }

    host.notify(.ThemeChanged)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(fixture("zip/archive.zip"))
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    completeExplorer(host, explorer)
    explorer.address.breadcrumb.clear()
    explorer.address.breadcrumb.addItem("Home")
    explorer.address.breadcrumb.addItem("zip/archive.zip")
    explorer.address.refreshPath()
    window.applyLayout()
    return window
}

// Folder traversal uses the visible buttons and restores their enabled state in both directions.
#test
{
    var host: Testing.HeadlessHost
    defer g_ExplorerClock = {}
    let window   = archivePage(ref host, light: false)
    let explorer = unwrap window.explorer
    let back     = explorer.backButton
    let forward  = explorer.forwardButton
    let up       = explorer.upButton
    window.updateCommandState()
    Swag.require(back.position.right() <= forward.position.x)
    Swag.require(forward.position.right() <= up.position.x)

    // The Commands glyph opens the strip's leading group; the traversal is in the folder's header.
    Swag.require(window.commandsCaptionButton.isLocallyVisible())
    Swag.require(window.informationCaptionButton.isLocallyVisible())
    Swag.require(window.informationCaptionButton.position.x > window.clientRect().width / 2)
    Swag.require(not back.isEnabled() and not forward.isEnabled())
    explorer.navigate(explorer.listing.path, "docs/")
    completeExplorer(ref host, explorer)
    window.updateCommandState()
    Swag.require(back.isEnabled() and not forward.isEnabled())
    back.sigPressed.call(cast(*Button, back))
    completeExplorer(ref host, explorer)
    window.updateCommandState()
    Swag.require(explorer.folder.isEmpty(), "the caption Back button navigates to the prior folder")
    Swag.require(not back.isEnabled(), "Back is disabled at the first history entry")
    Swag.require(forward.isEnabled(), "Forward is enabled after going back")
    forward.sigPressed.call(cast(*Button, forward))
    completeExplorer(ref host, explorer)
    Swag.require(explorer.folder == "docs/")
    up.sigPressed.call(cast(*Button, up))
    completeExplorer(ref host, explorer)
    Swag.require(explorer.folder.isEmpty())
    explorer.address.beginEdit()
    Swag.require(back.isVisible() and explorer.address.edit.isLocallyVisible())
}

internal func completeExtraction(host: *Testing.HeadlessHost, explorer: *Explorer)
{
    Threading.waitUntil("the extraction to end", func|host, explorer|()->bool
    {
        if explorer.extraction.started
        {
            explorer.extraction.task.wait()
            host.pump()
        }

        return not explorer.extraction.started
    })
}

// Extracting writes the members under the chosen folder, keeps a file already there, and says how
// it went in a toast; a chosen member lands without the folders above it, and no member's path
// leaves the chosen folder.
#test
{
    Swag.require(ArchiveExtraction.destination("C:/t", "", "../evil.txt").isEmpty())
    Swag.require(ArchiveExtraction.destination("C:/t", "", "a/../../evil.txt").isEmpty())
    if WINDOWS
    {
        Swag.require(ArchiveExtraction.destination("C:/t", "", ".. /evil.txt").isEmpty())
    }

    Swag.require(ArchiveExtraction.destination("C:/t", "docs/", "docs/").isEmpty())
    Swag.require(ArchiveExtraction.destination("C:/t", "docs/", "docs/readme.txt") == Path.combine("C:/t", "readme.txt"))

    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(fixture("zip/archive.zip"))
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)

    let target = Gui.Testing.tempFilePath("scope-extract-", "")
    defer discard catch Directory.delete(target, recurse: true)
    explorer.extractTo(target, all: true)
    completeExtraction(ref host, explorer)
    Swag.require(explorer.extraction.error.isEmpty() and
                 explorer.extraction.written > 0 and
                 not explorer.extraction.kept)
    Swag.require(File.exists(Path.combine(target, "docs", "readme.txt")))
    Swag.require(explorer.toast!.isLocallyVisible() and explorer.toast.detail == target)
    let written = explorer.extraction.written

    explorer.extractTo(target, all: true)
    completeExtraction(ref host, explorer)
    Swag.require(explorer.extraction.written == 0 and explorer.extraction.kept == written)

    let member = Gui.Testing.tempFilePath("scope-extract-member-", "")
    defer discard catch Directory.delete(member, recurse: true)
    explorer.navigate(explorer.listing.path, "docs/")
    completeExplorer(ref host, explorer)
    for ref entry, index in explorer.entries where entry.name == "readme.txt"
    {
        explorer.selected = index
    }

    explorer.extractTo(member, all: false)
    completeExtraction(ref host, explorer)
    Swag.require(explorer.extraction.written == 1 and File.exists(Path.combine(member, "readme.txt")))
}

// An archive member opens asynchronously with its logical name, then returns to its selected row.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(fixture("zip/archive.zip"))
    let explorer = unwrap window.explorer
    explorer.setMode(.Names)
    explorer.navigate(fixture("zip/archive.zip"), "docs/")
    completeExplorer(ref host, explorer)
    explorer.selected = 0
    explorer.activate(0)
    Swag.require(explorer.previews[0].started and explorer.previews[0].opening)

    // A second activation supersedes the extraction even if the first worker already finished.
    explorer.previews[0].task.wait()
    explorer.activate(0)
    for preview in explorer.previews
    {
        preview.task.wait()
    }

    host.pump()
    for preview in explorer.previews where preview.started
    {
        preview.task.wait()
        host.pump()
    }

    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView != null and not explorer.isLocallyVisible())
    Swag.require(Utf8.endsWith(explorer.displayPath(window.currentFile), "docs/readme.txt"))
    Swag.require(Path.isValidPathName(explorer.logicalPath(window.currentFile)))
    Swag.require(Path.fileName(explorer.logicalPath(window.currentFile)) == "readme.txt")
    Swag.require(window.folderFiles.isEmpty())

    Swag.require(window.isArchivePreview())
    window.closeFile()
    completeViewerRetirement(ref host, window)
    Swag.require(explorer.isLocallyVisible() and explorer.selected == 0)

    explorer.activate(0)
    window.closeFile()
    explorer.previews[0].task.wait()
    host.pump()
    Swag.require(not window.explorerActive and window.pendingFile.isEmpty() and window.currentView == null)
}

// Tile geometry remains bounded by the viewport even for a large folder, and survives mode changes.

// All palettes keep the gallery usable at minimum size, including French labels.
// Set SWAG_SCOPE_REVIEW to a directory inside the test sandbox to inspect the noncanonical palettes.
#test
{
    for palette in 3
    {
        var host: Testing.HeadlessHost
        host.setup(880, 420)
        defer discard catch host.app.setLanguage(ReferenceLanguage)
        registerAppStrings(ref host.app.resources)
        switch palette
        {
        case 0: host.theme.setDark()
        case 1: host.theme.setDark()
        case 2: host.theme.setLight()
        }

        host.notify(.ThemeChanged)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.openExplorer(fixture("zip/archive.zip"))
        let explorer = unwrap window.explorer
        explorer.setMode(.Names)
        completeExplorer(ref host, explorer)
        explorer.entries.clear()
        explorer.entries.add({name: "Documents", directory: true, attempted: true})
        for name in ["png/qrcode.png", "png/title.png", "cpp/sample.cpp", "A document with a long descriptive filename.pdf"]
        {
            with var entry: ExplorerEntry
            {
                .name      = name
                .path      = name
                .attempted = true
            }

            if Utf8.endsWith(name, ".png")
            {
                let image = expect Image.load(fixture(name))
                entry.texture = host.app.renderer.addImage(ref image)
            }

            explorer.entries.add(#move entry)
        }

        explorer.address.breadcrumb.clear()
        explorer.address.breadcrumb.addItem("Home")
        explorer.address.breadcrumb.addItem("Gallery")
        explorer.address.refreshPath()
        explorer.selected = 3
        explorer.setMode(.Medium)

        if palette == 2
        {
            discard expect host.app.setLanguage("fr")
            host.notify(.LanguageChanged)
            Swag.require(explorer.modeMenu.isLocallyVisible())
        }

        window.applyLayout()
        host.settleAnimations(window)
        Swag.require(explorer.grid.clientRect().height > 200)
        Swag.require(not window.searchBar.isLocallyVisible())
        explorer.revealFilter()
        Swag.require(window.searchBox.position.width > 100 and window.searchBox.hasFocus())

        // The opened filter shares the header line with the View button and the search glyph.
        let filterRect = window.searchBox.surfaceRect()
        let sortRect   = explorer.searchButton.surfaceRect()
        let toolsRect  = explorer.tools.surfaceRect()
        Swag.require(filterRect.height == Explorer.FieldHeight)
        Swag.require(filterRect.right() <= toolsRect.x or
                     filterRect.bottom() <= toolsRect.y or
                     filterRect.y >= toolsRect.bottom())
        Swag.require(explorer.modeMenu.surfaceRect().y == sortRect.y)
        host.moveMouse(explorer.grid.localToSurface(Math.Point{32, 32}))
        Swag.require(explorer.grid.hovered == 0)

        // Keep one publication pending to photograph its indicator without starting a decoder.
        explorer.refreshPreviewSettings()
        for ref entry in explorer.entries
        {
            entry.attempted = true
        }

        host.app.renderer.removeTexture(ref explorer.entries[2].texture)
        explorer.previews[0].index      = 2
        explorer.previews[0].generation = explorer.generation
        explorer.previews[0].submit(func() {})
        var image = host.render(window)
        Swag.require(explorer.grid.spinners[0].isLocallyVisible())
        explorer.previews[0].wait()
        explorer.grid.invalidate()
        discard host.render(window)
        Swag.require(not explorer.grid.spinners[0].isLocallyVisible())
        let review = Env.variable("SWAG_SCOPE_REVIEW")
        if not review.isEmpty()
        {
            expect image.save(Path.combine(review, Format.toString("explorer-palette-%.png", palette)))
        }
    }
}

// Returning to Explorer follows the current file, even when a previous location was retained.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(fixture("zip/archive.zip"))
    let explorer = unwrap window.explorer
    explorer.setMode(.Names)
    completeExplorer(ref host, explorer)
    window.queueFile(fixture("txt/comprehensive.txt"))
    completeQueuedViewerFile(ref host, window)
    window.exploreFolder()
    completeExplorer(ref host, explorer)
    Swag.require(window.isExploring() and not explorer.listing.isArchive)
    Swag.require(explorer.listing.path == (expect Path.absolute(unwrap Path.directoryName(fixture("txt/comprehensive.txt")))))
}
