#global private

using Core, Gui, Pixel

struct PinFolderArguments { path: String }

struct PinFolderCall
{
    name, target: String
    arguments:    PinFolderArguments
}

// Opening a different place must expose its loading state before the listing task can publish.
#test
{
    let firstFile  = isolatedScopeFixture("txt/comprehensive.txt", asName: "previous.txt")
    let secondFile = isolatedScopeFixture("txt/comprehensive.txt", asName: "destination.txt")
    defer discardIsolatedScopeFixture(firstFile)
    defer discardIsolatedScopeFixture(secondFile)
    let first       = unwrap Path.directoryName(firstFile)
    let second      = unwrap Path.directoryName(secondFile)
    var destination = String.from(second)
    #static if WINDOWS
    {
        destination.replace("/", "\\")
    }

    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(first)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)

    for mode in [ExplorerMode.Names, .Medium]
    {
        explorer.setMode(mode)
        Swag.require(explorer.list.isLocallyVisible() or explorer.scroll.isLocallyVisible())
        window.sendCommandEvent(ViewerCommands.Places)
        Swag.require(explorer.showingPlaces())
        Swag.require(window.runWindowCommand(ViewerCommands.OpenPlace, [Format.toString("path: %", destination)]))
        explorer.load.task.wait()
        Swag.require(explorer.load.started and Path.equals(explorer.listing.path, first))
        Swag.require(explorer.isLocallyVisible() and not window.home.isLocallyVisible())
        Swag.require(not explorer.list.isLocallyVisible() and not explorer.scroll.isLocallyVisible(),
                     "the previous place is visible before the destination listing publishes")
        Swag.require(Path.equals(explorer.locationText(), second))
        Swag.require(explorer.footLabel.text().count == 0)
        let showAt = explorer.loadingWantedSince + ViewerWindow.LoadingShowDelayMicroseconds
        explorer.updateFolderSpinner(showAt - 1)
        Swag.require(not explorer.loadingSpinner.isLocallyVisible())
        explorer.updateFolderSpinner(showAt)
        Swag.require(explorer.loadingSpinner.isLocallyVisible())
        Swag.require(explorer.loadingSpinner.position.horzCenter() == explorer.clientRect().horzCenter())

        explorer.setMode(mode == .Names ? .Medium : .Names)
        Swag.require(not explorer.list.isLocallyVisible() and not explorer.scroll.isLocallyVisible())
        Swag.require(explorer.footLabel.text().count == 0)
        Swag.require(explorer.load.result.entries[0].lines == 0)
        completeExplorer(ref host, explorer)
        Swag.require(explorer.list.isLocallyVisible() or explorer.scroll.isLocallyVisible())
        Swag.require(explorer.shown.count == 1 and Path.equals(explorer.entries[explorer.shown[0]].path, secondFile))

        let hideAt = showAt + ViewerWindow.LoadingMinVisibleMicroseconds
        explorer.updateFolderSpinner(hideAt - 1)
        Swag.require(explorer.loadingSpinner.isLocallyVisible())
        explorer.updateFolderSpinner(hideAt)
        Swag.require(not explorer.loadingSpinner.isLocallyVisible())

        window.openExplorer(first)
        completeExplorer(ref host, explorer)
    }
}

// Places leaves a file preview and shows its folder among the recent places.
#test
{
    let file = isolatedScopeFixture("txt/comprehensive.txt")
    defer discardIsolatedScopeFixture(file)
    let folder = unwrap Path.directoryName(file)
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.activate(explorer.shown[0])
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.explorerActive and not window.isExploring())
    window.sendCommandEvent(ViewerCommands.Places)
    Swag.require(window.isExploring() and explorer.showingPlaces())
    let places = unwrap explorer.placesPage
    completeHomeFolders(ref host, places)
    Swag.require(places.places.count == 1 and Path.equals(places.places[0].folder, folder))
}

// A completed failure belongs to the superseded request, even when its task event arrives
// after the user has asked for another folder.
#test
{
    let file = isolatedScopeFixture("txt/comprehensive.txt")
    defer discardIsolatedScopeFixture(file)
    let folder  = unwrap Path.directoryName(file)
    let missing = Path.combine(folder, "Missing")
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(missing)
    let explorer = unwrap window.explorer
    explorer.setMode(.Names)
    explorer.load.task.wait()
    Swag.require(explorer.load.started and not explorer.load.error.isEmpty())

    explorer.navigate(folder)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.listingRevision == 1 and Path.equals(explorer.listing.path, folder))
    Swag.require(explorer.entries.count == 1 and Path.equals(explorer.entries[0].path, file))
    Swag.require(not explorer.failure.isLocallyVisible() and explorer.list.isLocallyVisible())
}

// A refresh triggered while the first scan is awaiting publication rescans the folder. Both
// refreshes retire their cache identity, and only the final order and contents reach the list.
#test
{
    let file = isolatedScopeFixture("txt/comprehensive.txt", asName: "alpha.txt")
    defer discardIsolatedScopeFixture(file)
    let folder = unwrap Path.directoryName(file)
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.setMode(.Names)
    explorer.load.task.wait()
    Swag.require(explorer.load.started and explorer.load.result.entries.count == 1)

    expect File.writeAllText(Path.combine(folder, "zulu.txt"), "added after the scan")
    let originalEpoch = explorer.previewEpoch
    explorer.forceRefresh()
    let firstEpoch = explorer.previewEpoch
    explorer.forceRefresh()
    explorer.sortBy(0, true)
    Swag.require(originalEpoch < firstEpoch and firstEpoch < explorer.previewEpoch)
    completeExplorer(ref host, explorer)

    Swag.require(explorer.listingRevision == 1 and explorer.history.entries.count == 1)
    Swag.require(explorer.shown.count == 2 and explorer.descending)
    Swag.require(explorer.entries[explorer.shown[0]].name == "zulu.txt")
    Swag.require(explorer.entries[explorer.shown[1]].name == "alpha.txt")
}

// A navigation from the middle of history replaces its old forward branch.
#test
{
    let root = Testing.tempFilePath("scope-history-branch-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let first  = Path.combine(root, "first")
    let second = Path.combine(root, "second")
    let third  = Path.combine(root, "third")
    for folder in [first, second, third]
    {
        expect Directory.create(deref folder)
    }

    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(first)
    let explorer = unwrap window.explorer
    explorer.setMode(.Names)
    completeExplorer(ref host, explorer)
    explorer.navigate(second)
    completeExplorer(ref host, explorer)
    explorer.goBack()
    completeExplorer(ref host, explorer)
    Swag.require(explorer.history.canGoForward())

    explorer.navigate(third)
    completeExplorer(ref host, explorer)
    Swag.require(not explorer.history.canGoForward() and explorer.history.entries.count == 2)
    explorer.goForward()
    Swag.require(not explorer.load.started and Path.equals(explorer.listing.path, third))
    explorer.goBack()
    completeExplorer(ref host, explorer)
    Swag.require(Path.equals(explorer.listing.path, first))
    explorer.goForward()
    completeExplorer(ref host, explorer)
    Swag.require(Path.equals(explorer.listing.path, third))
}

// Requests for different folders inside the same archive have distinct contents and history.
#test
{
    let archive = scopeTestFixturePath("zip/archive.zip")
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(archive)
    let explorer = unwrap window.explorer
    explorer.setMode(.Names)
    completeExplorer(ref host, explorer)
    let revision = explorer.listingRevision

    explorer.navigate(archive, "docs/")
    explorer.load.task.wait()
    Swag.require(explorer.load.started and explorer.load.folder == "docs/")
    explorer.navigate(archive, "data/")
    completeExplorer(ref host, explorer)

    Swag.require(explorer.listingRevision == revision + 1 and explorer.folder == "data/")
    Swag.require(not explorer.entries.isEmpty())
    for ref entry in explorer.entries
    {
        Swag.require(Utf8.startsWith(entry.path.toString(), "data/"))
    }

    explorer.goBack()
    completeExplorer(ref host, explorer)
    Swag.require(explorer.folder == "docs/" and explorer.entries.count == 1)
    Swag.require(explorer.entries[0].name == "readme.txt")
    explorer.goUp()
    completeExplorer(ref host, explorer)
    Swag.require(explorer.folder.isEmpty() and not explorer.history.canGoForward())
}

// Going up from a volume reaches Places even while a listing is loading.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let folder = expect Path.absolute(scopeTestFixtureDirectory())
    let root   = unwrap Path.rootName(folder)
    window.home.useDrives = true
    window.openExplorer(root)
    let explorer = unwrap window.explorer
    window.togglePinnedFolder(root)

    Swag.require(explorer.canGoUp() and window.runCommand(ViewerCommands.Up))
    completeExplorer(ref host, explorer)
    let places = unwrap explorer.placesPage
    completeHomeFolders(ref host, places)
    Swag.require(explorer.showingPlaces() and not explorer.canGoUp() and explorer.history.canGoBack())
    Swag.require(places.places[0].group == .Pinned and Path.equals(places.places[0].folder, root))
    var driveShown: bool
    for ref place in places.places where place.group == .Drives and Path.equals(place.folder, root)
    {
        driveShown = true
    }

    Swag.require(driveShown)
}

// The folder menu pins its own path, and the Places page keeps its focus and visible rows.
#test
{
    let root = Testing.tempFilePath("scope-places-pin-scroll-", "")
    let listingFolder = Path.combine(root, "Inside")
    expect Directory.create(listingFolder, recurse: true)
    defer catch Directory.delete(root, recurse: true)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, height: 330)
    defer host.shutdown()
    let window = workspace.primary
    window.home.useSystemPlaces = true
    for kind in ViewerHomeFolders.SystemPlaceKinds
    {
        let folder = Path.combine(root, Format.toString("Known %", cast(u32, kind)))
        expect Directory.create(folder)
        window.systemPlaces.add(folder)
    }

    for i in ViewerHomeFolders.MaxRecent
    {
        let folder = Path.combine(root, Format.toString("Recent %", i))
        expect Directory.create(folder)
        window.rememberExplored(folder, listed: true)
    }

    window.openExplorer(root)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    var childRow = Swag.U64.Max
    for index, row in explorer.shown where explorer.entries[index].directory and explorer.entries[index].name == "Inside"
    {
        childRow = row
        break
    }

    Swag.require(childRow < explorer.shown.count, "The child folder must be in the listing")
    host.clickPopupMenuItemWhenShown(ViewerCommands.PinFolder)
    explorer.showEntryMenu(childRow, explorer.localToSurface(Math.Point{32, 90}))
    Swag.require(host.autoHandled, host.autoFailure)
    host.pumpPostedEvents()
    Swag.require(window.isFolderPinned(listingFolder) and not window.isFolderPinned(root),
                 Format.toString("Pinned paths: %", window.pinnedFolders.count))
    Swag.require(window.runCommand(ViewerCommands.Places))
    let places = unwrap explorer.placesPage
    completeHomeFolders(ref host, places)
    places.scrollBy(ViewerHome.PlaceHeight * 4)
    Swag.require(places.scrollY > 0)
    var focused = Swag.U64.Max
    for index in places.places.count where places.places[index].group == .Folders and places.placeShown(index)
    {
        focused = index
        break
    }

    Swag.require(focused < places.places.count)
    let folder = String.from(places.places[focused].folder)
    let y      = places.placeRect(focused).y
    places.placeTargets[focused].setFocus()

    let commands = expect window.lens.listMcpCommands(#raw """{"query":"scope.explore.pinFolder","target":"scope.explorer"}""")
    Swag.require(Utf8.contains(commands, ViewerCommands.PinFolder) and Utf8.contains(commands, "path"))
    var call = PinFolderCall{name: String.from(ViewerCommands.PinFolder), target: String.from("scope.explorer")}
    call.arguments.path = window.systemPlaces[0]
    let request = expect Mcp.encode(call)
    let reply   = expect window.lens.runMcpCommand(request)
    Swag.require(reply == "{}" and window.isFolderPinned(window.systemPlaces[0]))
    completeHomeFolders(ref host, places)

    let updated = focused + 1
    Swag.require(places.places[updated].group == .Folders and Path.equals(places.places[updated].folder, folder))
    Swag.require(places.placeTargets[updated].hasFocus() and places.placeRect(updated).y == y)
    Swag.require(explorer.showingPlaces())
}

// A failed listing gives its reason the document area and keeps unavailable navigation inert.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    explorer.setPosition(Math.Rectangle{0, 0, 960, 640})
    explorer.listing.path = #os == Swag.TargetOs.Windows ? "C:/" : "/"
    Swag.require(not explorer.canGoUp())
    explorer.goUp()
    Swag.require(explorer.requested.isEmpty())

    let missing = Path.combine(Env.getSpecialDirectory(.Temp), Guid64.random().toString())
    explorer.navigate(missing)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.failure.isLocallyVisible())
    Swag.require(not explorer.list.isLocallyVisible() and not explorer.scroll.isLocallyVisible())
    Swag.require(explorer.failure.summaryLabel.text() == appStrings().explore_ReadFailed)
    Swag.require(explorer.failure.reasonLabel.text().count != 0 and explorer.status.text().count == 0)

    explorer.setMode(.Names)
    explorer.navigate(testSourceRoot(#curlocation))
    completeExplorer(ref host, explorer)
    Swag.require(not explorer.failure.isLocallyVisible() and explorer.list.isLocallyVisible())
}

// Every filesystem ancestor and every archive folder can be selected independently.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    explorer.setMode(.Names)
    let archive = scopeTestFixturePath("zip/archive.zip")
    explorer.listing = expect ExplorerListing.load(archive)
    explorer.folder  = "docs/"
    explorer.updateBreadcrumb()
    let breadcrumb = explorer.address.breadcrumb

    // The breadcrumb includes the current archive folder above the page title.
    Swag.require(breadcrumb.items.count > 2)
    let count = breadcrumb.items.count
    Swag.require(breadcrumb.items.back().name == "docs")
    Swag.require(not breadcrumb.quiet and explorer.title.text() == "docs")
    let menu = MenuCtrl.createPopup(breadcrumb)
    defer menu.destroy()
    explorer.fillBreadcrumbMenu(count - 2, menu)
    Swag.require(menu.items.count == 2)
    let item = unwrap menu.items[1]
    Swag.require(item.name.text == "docs")
    Swag.require(item.icon.isValid() and item.icon.color == host.theme.colors.fileKind_Folder)
    let folderTarget = String.from(unwrap item.id)
    Swag.require(folderTarget == Format.toString("%\n%", explorer.listing.path, "docs/"))
    explorer.navigateBreadcrumb(folderTarget)
    Swag.require(explorer.requested == explorer.listing.path and explorer.requestedFolder == "docs/")
    explorer.load.wait()
    host.pump()

    let parent = count - 3
    explorer.fillBreadcrumbMenu(parent, menu)
    for entry in menu.items
    {
        Swag.require(entry!.icon.color == host.theme.colors.fileKind_Folder)
    }

    for ref target in explorer.menuPaths
    {
        Swag.require(not Utf8.endsWith(deref target, "zip/archive.zip\n"))
    }

    // Typing starts on the whole location, selected, and the focus leaving gives the path back.
    explorer.folder = ""
    explorer.updateBreadcrumb()
    Swag.require(explorer.locationText() == explorer.listing.path)
    let address = explorer.address
    address.beginEdit()
    Swag.require(address.edit.isLocallyVisible() and not address.pathScroll.isLocallyVisible())
    Swag.require(explorer.locationText() == address.edit.text())
    explorer.focusContent()
    Swag.require(not address.edit.isLocallyVisible() and address.pathScroll.isLocallyVisible())

    // A location typed in the address reaches a folder inside the archive as well as the archive's
    // own folder, with or without the quotes a copied path comes between.
    Swag.require(explorer.navigateTyped(Format.toString("\"%/data\"", explorer.listing.path)))
    Swag.require(explorer.requested == explorer.listing.path and explorer.requestedFolder == "data/")
    explorer.load.wait()
    host.pump()
    Swag.require(not explorer.navigateTyped(Format.toString("%/missing folder", explorer.listing.path)))
    Swag.require(explorer.requestedFolder == "data/")
    let folder = expect Path.absolute(unwrap Path.directoryName(archive))
    Swag.require(explorer.navigateTyped(Format.toString("  %  ", folder)))
    Swag.require(Path.equals(explorer.requested, folder) and explorer.requestedFolder.isEmpty(),
                 Format.toString("requested %/%; expected %", explorer.requested, explorer.requestedFolder, folder))
    explorer.load.wait()
    host.pump()
    Swag.require(not explorer.navigateTyped(Path.combine(folder, "no such folder")))
}

// Opening the folder history in the lens reads saved entries without probing their volumes or last files.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window  = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    var missing = Path.combine(Env.getSpecialDirectory(.Temp), Guid64.random().toString())
    window.folderHistory.add({folder: missing, file: Path.combine(missing, "missing.txt")})
    window.lens.open("/")
    Swag.require(lensHasEntry(window, Path.fileName(missing) orelse missing.toString()))
    Swag.require(window.currentFile.isEmpty())
    window.lens.close()
}

// A short absolute path stays visible at minimum width without a redundant centered title, and
// its current segment opens editing.
#test
{
    const Root = #os == Swag.TargetOs.Windows ? "Z:/" : "/"
    let location = Path.combine(Root, "Films")
    for light in [false, true]
    {
        var host: Testing.HeadlessHost
        host.setup(ViewerWindow.MinWidth, 680)
        shipFrame(ref host)
        if light
        {
            host.theme.setLight()
        }

        host.notify(.ThemeChanged)
        let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        let explorer = Explorer.create(window.documentPanel, window)
        explorer.listing.path = location
        explorer.updateBreadcrumb()
        explorer.layoutTools()
        window.applyLayout()
        let address = explorer.address
        Swag.require(address.breadcrumb.items.count == 2)
        Swag.require(address.breadcrumb.items[0].name == Root)
        Swag.require(address.breadcrumb.items[0].hasArrow)
        Swag.require(address.breadcrumb.items[1].name == "Films")
        Swag.require(not address.breadcrumb.items[1].hasArrow)
        Swag.require(address.breadcrumb.scrollPos.x == 0)
        Swag.require(address.isLocallyVisible())
        Swag.require(not explorer.title.isLocallyVisible())
        let information = window.informationCaptionButton.surfaceRect()
        Swag.require(information.x > window.clientRect().width / 2)
        Swag.require(explorer.upButton.surfaceRect().right() <= address.surfaceRect().x)
        var point = address.breadcrumb.localToSurface(address.breadcrumb.items.back().bodyRect.center())
        Swag.require(address.focusPolicy == .Click)
        host.surface.surfaceToScreen(ref point)
        host.click(point)
        Swag.require(address.edit.isLocallyVisible() and address.edit.text() == location)
        host.keyPress(.Escape)
        Swag.require(not address.edit.isLocallyVisible())
    }
}
