#global private

using Core, Pixel, Gui, Viewers

// The fixed afternoon the home writes its times against, so the pictures do not age.
internal const HomeNow = 17_u64 * Time.TicksPerHour + 50 * Time.TicksPerMinute + 739_000_u64 * Time.TicksPerDay

func homeFixture(name: string)->String => scopeTestFixturePath(name, #curlocation)

// System places remain available to Explorer when Home already has a recent folder.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)
    let datas  = scopeTestFixtureDirectory()
    window.home.useSystemPlaces = true
    window.systemPlaces.clear()
    window.exploredFolders.clear()
    window.exploredFolders.add(datas)

    window.home.refresh()
    completeHomeFolders(ref host, window.home)
    Swag.require(window.systemPlaces.count == ViewerHomeFolders.SystemPlaceKinds.count)
    let places = ref window.home.places
    Swag.require(window.home.explored and places.back().folder == datas and places.back().group == .Recent)
    for ref place in places
    {
        Swag.require(place.group == .Folders or place.group == .Recent)
    }
}

// The places are one list in sections, each folder once: a pinned folder that is away stays
// listed, faded and unavailable; the folders explored lately follow the drives.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)
    let datas  = scopeTestFixtureDirectory()
    let away   = Path.combine(datas, "no such folder")
    window.pinnedFolders.clear()
    window.pinnedFolders.add(away)
    window.pinnedFolders.add(datas)
    window.exploredFolders.clear()
    window.exploredFolders.add(datas)
    window.exploredFolders.add(Path.directoryName(datas) orelse "")
    window.home.useDrives = true
    window.home.refresh()
    completeHomeFolders(ref host, window.home)

    let home   = window.home
    let places = ref home.places
    Swag.require(places.count >= 4 and places[0].group == .Pinned and places[1].group == .Pinned)
    Swag.require(not places[0].available)
    // Every place listed has had its answer, so no spinner is left.
    for ref place in places
    {
        Swag.require(place.checked)
    }

    host.moveMouse(home.localToSurface(home.placeRect(0).center()))
    Swag.require(home.toolTip == appStrings().home_Unavailable)
    Swag.require(places[1].available and home.placeName(1) == "fixtures")
    Swag.require(places.back().group == .Recent and home.explored)

    var drives = 0_u64
    for ref place, index in places
    {
        Swag.require(index == 0 or cast(u32, place.group) >= cast(u32, places[index - 1].group))
        if place.group == .Drives
        {
            drives += 1
            Swag.require(home.placeName(index).count != 0)
            Swag.require(home.placeDetail(index).isEmpty())
        }

        if place.group == .Recent
        {
            Swag.require(not Path.equals(place.folder, datas))
        }
    }

    Swag.require(drives != 0)
    let place = home.layout()
    Swag.require(home.placeLabelRect(0, ref place).height == ViewerHome.LabelHeight)
    Swag.require(home.placeLabelRect(1, ref place).height == 0)
}

// Builds a window whose history holds six fixtures opened over the last days and two explored
// folders, on the theme of `light`, with the application mark the home shows.
internal func homeWindow(host: *Testing.HeadlessHost, light: bool, height = 640, fixedVideoPreview = false)->*ViewerWindow
{
    var fixedVideoPreviewKey: String
    defer
    {
        if fixedVideoPreviewKey.count
        {
            catch File.delete(fixedVideoPreviewKey)
        }
    }

    host.setup(960, height)
    shipFrame(host)
    host.app.setAppIcon(expect Image.decode(".png", AppIcon))
    if light
    {
        host.theme.setLight()
    }
    else
    {
        host.theme.setDark()
    }

    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
    host.notify(.ThemeChanged)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.resize(960, height)

    const Names: [6] string = ["md/comprehensive.md", "cpp/sample.cpp", "png/title.png", "pdf/sample.pdf", "wav/pacman-beginning.wav", "mkv/ffmpeg-h264-two-aac.mkv"]
    let hours: [6] u64 = [0, 1, 6, 30, 32, 100]
    for name, i in Names
    {
        window.recent.add(homeFixture(name))
        window.recentOpened.add(HomeNow - hours[i] * Time.TicksPerHour - 8 * Time.TicksPerMinute)
    }

    if fixedVideoPreview
    {
        // The native video decoders can produce different preview pixels on Windows and Linux.
        // Home's visual test owns a lossless cached preview so it checks the layout on both hosts.
        let video    = homeFixture(Names[5])
        let settings = ThumbnailSettings.capture(window, localArtworkOnly: true)
        fixedVideoPreviewKey = expect ThumbnailCache.key(video, settings: ThumbnailSettings.cacheIdentity(settings, video))
        var image = expect Image.load(homeFixture("png/qrcode.png"))
        expect ThumbnailCache.write(fixedVideoPreviewKey, ref image, video)
    }

    let first = homeFixture(Names[0])
    let datas = Path.directoryName(first) orelse ""
    window.systemPlaces.clear()
    window.rememberExplored(Path.directoryName(datas) orelse "")
    window.rememberExplored(datas)
    window.home.now = HomeNow
    window.showEmpty(appStrings().ui_DropTitle)

    window.applyLayout()
    completeHomePreviews(host, window.home)
    return window
}

// Archives are files in recent history, even when the Archive alternative has explored them.
// Older saved folder histories can contain archives and must not draw them as places.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false, height: 760)
    let datas  = scopeTestFixtureDirectory()
    let zip    = homeFixture("zip/archive.zip")
    let cbz    = homeFixture("cbz/sample.cbz")
    let epub   = homeFixture("epub/sample.epub")

    window.exploredFolders.clear()
    window.systemPlaces.clear()
    window.rememberExplored(zip)
    window.rememberExplored(cbz)
    window.rememberExplored(epub)
    Swag.require(window.exploredFolders.isEmpty())

    window.exploredFolders.add(zip)
    window.exploredFolders.add(cbz)
    window.exploredFolders.add(epub)
    window.home.refresh()
    completeHomeFolders(ref host, window.home)
    Swag.require(not window.home.explored and window.home.places.isEmpty())

    window.systemPlaces.add(datas)
    window.home.refresh()
    completeHomeFolders(ref host, window.home)
    Swag.require(not window.home.explored and window.home.places.count == 1)

    // A folder is listed once: a known folder explored lately stays among the known ones.
    window.rememberExplored(datas)
    window.rememberRecent(cbz)
    window.home.refresh()
    completeHomeFolders(ref host, window.home)
    Swag.require(not window.home.explored and
                 window.home.places.count == 1 and
                 window.home.places[0].group == .Folders)
    Swag.require(window.home.placeName(0) == "fixtures" and window.home.rows[0].file == cbz)
}

// Lets every picture the home asked for arrive, so a capture does not depend on worker speed.
internal func completeHomePreviews(host: *Testing.HeadlessHost, home: *ViewerHome)
{
    completeHomeFolders(host, home)
    Threading.waitUntil("the home previews", func|host, home|()->bool
    {
        if home.previewsSettled()
        {
            return true
        }

        home.preview.task.wait()
        host.pump()
        return home.previewsSettled()
    })
}

// A slow folder probe cannot hold up the home or a subsequent history change. Its stale result
// must not restore a folder the reader removed while it was running.
#test
{
    // A JIT executor runs inline, so this blocking gate requires the native test pass.
    if Swag.jit()
    {
        return
    }

    var release: Sync.Event
    release.init(manual: true)
    var held: Swag.Task
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let home   = window.home
    completeHomeFolders(ref host, home)
    if not home.folders.executor.isStarted()
    {
        home.folders.executor.start()
    }

    held.submit(func|gate = ref release|() { gate.wait() }, executor: ref home.folders.executor)
    defer release.signal()

    let datas = scopeTestFixtureDirectory()
    window.systemPlaces.clear()
    window.exploredFolders.clear()
    window.exploredFolders.add(datas)
    home.refresh()
    Swag.require(home.folders.started and not home.folders.isDone())
    Swag.require(home.openButton.isLocallyVisible() and home.exploreButton.isLocallyVisible())
    Swag.require(home.places.count == 1 and home.places[0].folder == datas)
    Swag.require(home.layout().places.x > home.layout().column.right())

    window.exploredFolders.clear()
    window.systemPlaces.add(Path.combine(datas, "unavailable"))
    window.systemPlaces.add(datas)
    home.refresh()
    Swag.require(home.folders.started and home.folders.task.isCancelled())
    host.pump()
    Swag.require(not home.folders.isDone())

    release.signal()
    completeHomeFolders(ref host, home)
    held.wait()
    Swag.require(not home.explored and home.places.count == 1)
    Swag.require(home.places[0].folder == datas and window.exploredFolders.isEmpty())
}

// Clear opens after a completed click, supports cancelling the gesture, and keeps its trigger
// visible while the menu owns the pointer. Cancelling the confirmation preserves the history.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)
    let button = window.home.clearButton
    Swag.require(button.isLocallyVisible() and button.arrowPosition == .RightDownward)
    var clear = button.surfaceRect().center()
    host.surface.surfaceToScreen(ref clear)

    var sawMenu: bool
    host.app.sigFrame += func|host = ref host, home = window.home, sawMenu = ref sawMenu|(_)
    {
        let menu = host.capturedPopupMenu()
        if not menu
        {
            return
        }

        deref sawMenu = true
        Swag.require(home.clearButton.isLocallyVisible())
        var point = menu.surfaceRect().center()
        host.surface.surfaceToScreen(ref point)
        host.moveMouse(point)
        Swag.require(not home.pointerIn and home.clearButton.isLocallyVisible())
    }

    host.clickPopupMenuItemWhenShown("scope.home.clear.all")
    host.thenClickModalButton(Dialog.BtnNo)
    host.mouseDown(clear)
    Swag.require(button.mouseCapture() == button)
    Swag.require(host.capturedPopupMenu() == null)
    host.mouseUp(clear)
    Swag.require(sawMenu and host.autoHandled and window.recent.count == 6)
    Swag.require(button.isLocallyVisible() and button.mouseCapture() == null)

    // Releasing outside the command cancels this click.
    host.mouseDown(clear)
    host.moveMouse({0, 0})
    host.mouseUp({0, 0})
    Swag.require(button.mouseCapture() == null and host.capturedPopupMenu() == null)
    Swag.require(window.recent.count == 6)

    host.clickPopupMenuItemWhenShown("scope.home.clear.all")
    host.thenClickModalButton(Dialog.BtnYes)
    button.setFocus()
    host.keyPress(.Return)
    Swag.require(host.autoHandled and window.recent.isEmpty() and window.home.rows.isEmpty())
    Swag.require(not button.isLocallyVisible())
    Swag.require(window.home.openButton.isLocallyVisible() and window.home.exploreButton.isLocallyVisible())
}

// A row opens its file; its remove button and Delete ask before taking it out of the history.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)

    let button = window.home.removeButton
    Swag.require(not button.isLocallyVisible())
    let picture    = window.home.pictureRect(1)
    let size       = host.theme.metrics.control_InspectorHeight
    let buttonRect = Math.Rectangle{picture.right() - size - 4, picture.y + 4, size, size}
    Swag.require(window.home.removeRect(1) == buttonRect and window.home.rowRect(1).contains(buttonRect.center()))
    let point       = buttonRect.center()
    let screenPoint = window.home.localToSurface(point)
    host.moveMouse(screenPoint)
    Swag.require(window.home.hovered == 1 and button.isLocallyVisible())
    Swag.require(button.position == buttonRect)
    let clickPoint = window.home.localToSurface(button.position.center())
    Swag.require(host.mouseTargetAt(clickPoint) == button)
    host.moveMouse(clickPoint)
    Swag.require(window.home.pointerIn and window.home.hovered == 1 and button.isLocallyVisible())

    let second = String.from(window.home.rows[1].file)
    host.clickModalButtonWhenShown(Dialog.BtnNo)
    host.click(clickPoint)
    Swag.require(window.recent.count == 6 and window.recent.contains(second))

    host.clickModalButtonWhenShown(Dialog.BtnYes)
    host.click(clickPoint)
    Swag.require(window.recent.count == 5 and
                 window.recentOpened.count == 5 and
                 not window.recent.contains(second))
    Swag.require(window.home.rows.count == 5)

    window.home.setFocus()
    window.home.chosen = 0
    host.clickModalButtonWhenShown(Dialog.BtnNo)
    host.keyPress(.Delete)
    Swag.require(window.recent.count == 5 and window.home.rows.count == 5)

    window.recent.add(homeFixture("gone-for-good.txt"))
    window.recentOpened.add(HomeNow)
    window.removeMissingRecent()
    window.historyCleanup.task.wait()
    host.pump()
    Swag.require(window.recent.count == 5 and not window.recent.contains(String.from(homeFixture("gone-for-good.txt"))))

    // The fixtures were opened in the year 2025 of the fixed clock; the real one is later.
    Swag.require(window.olderRecentCount() == 5)
    window.removeOlderRecent()
    Swag.require(window.recent.isEmpty() and window.recentOpened.isEmpty() and window.home.rows.isEmpty())
}

// Pictures and Open actions activate history entries; their captions only identify them.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)
    let home   = window.home
    let place  = home.layout()

    host.moveMouse(home.localToSurface(place.heroText.center()))
    Swag.require(home.hovered == Swag.U64.Max and not home.removeButton.isLocallyVisible())
    let title = home.localToSurface(Math.Point{place.heroText.x + 8, place.heroText.y + 10})
    host.click(title)
    Swag.require(home.isLocallyVisible() and window.pendingFile.isEmpty())

    host.moveMouse(home.localToSurface(home.resumeButton.position.center()))
    Swag.require(home.hovered == Swag.U64.Max and not home.removeButton.isLocallyVisible())

    const OldImage = 2_u64
    let picture = home.pictureRect(OldImage)
    host.moveMouse(home.localToSurface(picture.center()))
    Swag.require(home.hovered == OldImage and home.removeButton.isLocallyVisible())

    let caption = Math.Point{picture.center().x, picture.bottom() + FileTile.captionHeight(home) * 0.5}
    let target  = home.localToSurface(caption)
    host.moveMouse(target)
    Swag.require(home.hovered == Swag.U64.Max and not home.removeButton.isLocallyVisible())
    Swag.require(home.rowRect(OldImage).contains(caption))
    Swag.require(host.mouseTargetAt(target) == home)

    host.click(target)
    Swag.require(home.isLocallyVisible() and window.pendingFile.isEmpty())

    var file       = String.from(home.rows[OldImage].file)
    let imagePoint = home.localToSurface(picture.center())
    host.click(imagePoint)
    Swag.require(home.chosen == OldImage)
    Swag.require(window.pendingFile == file)
    completeViewerWindowClassification(ref host, window)
    Swag.require(not home.isLocallyVisible())
    Path.normalize(ref file)
    Swag.require(Path.equals(window.openingFile.absoluteFileName, file))
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(window.currentFile, file) and window.currentView is Picture.Panel)
}

// Opening a missing home row offers to forget that exact history entry and leaves the home
// invitation in place whether the reader keeps or removes it.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)
    window.home.removeRow(5)

    let missing = homeFixture("gone-for-good.txt")
    window.recent.add(missing)
    window.recentOpened.add(HomeNow)
    window.home.refresh()
    Swag.require(not File.exists(missing))

    host.clickModalButtonWhenShown(Dialog.BtnNo)
    window.queueFile(missing.toString(), offerForgetMissing: true)
    Swag.require(window.home.isLocallyVisible() and window.home.message.isEmpty())
    completeViewerWindowClassification(ref host, window)
    Swag.require(host.autoHandled and window.home.isLocallyVisible())
    Swag.require(window.home.message.isEmpty() and window.recent.contains(missing))

    host.clickModalButtonWhenShown(Dialog.BtnYes)
    window.queueFile(missing.toString(), offerForgetMissing: true)
    Swag.require(window.home.isLocallyVisible() and window.home.message.isEmpty())
    completeViewerWindowClassification(ref host, window)
    Swag.require(host.autoHandled and window.home.isLocallyVisible())
    Swag.require(window.home.message.isEmpty() and not window.recent.contains(missing))
}

// The places stand beside the reading, under the direct actions that share its top. A short
// window scrolls the page down to its last tile; a tall one does not scroll. A narrow one lists
// the places under the reading and gives the direct actions back their buttons.
#test
{
    var host: Testing.HeadlessHost
    let home  = homeWindow(ref host, false).home
    let place = home.layout()
    Swag.require(home.places.count == 2 and place.places.x == place.column.right() + ViewerHome.PlacesGap)
    Swag.require(place.rowActions and place.places.y > home.actionRect(1).bottom())
    Swag.require(home.placeRect(0).x + ViewerHome.PlaceInset == place.places.x and home.actionRect(0).x == home.placeRect(0).x)
    Swag.require(place.scrollRange > 0 and home.scrollY == 0)

    host.mouseWheel(home.localToSurface(Math.Point{place.places.x + 20, place.places.bottom() + 8}), -100)
    let scrolled = home.layout()
    Swag.require(home.scrollY == scrolled.scrollRange and scrolled.column.y == place.column.y - home.scrollY)
    Swag.require(home.actionRect(0).y == scrolled.actions and scrolled.actions == place.actions - home.scrollY)
    Swag.require(home.rowRect(5).bottom() <= home.clientRect().bottom() - ViewerHome.BottomReserve)
    home.scrollBy(-10_000)
    Swag.require(home.scrollY == 0)

    var tallHost: Testing.HeadlessHost
    let tall      = homeWindow(ref tallHost, false, height: 900).home
    let tallPlace = tall.layout()
    Swag.require(tallPlace.scrollRange == 0 and tall.placeShown(1))
    Swag.require(tall.placeRect(1).bottom() <= tall.clientRect().bottom() - ViewerHome.BottomReserve)

    // A narrow window lists the places under the reading, on the edge the reading keeps.
    tall.window.resize(640, 900)
    tall.window.applyLayout()
    let narrow = tall.layout()
    Swag.require(narrow.places.x == narrow.column.x and narrow.places.y > narrow.column.bottom())
    // The actions stay rows of the one column, between the reading and the places.
    Swag.require(narrow.rowActions and
                 not tall.openButton.isLocallyVisible() and
                 not tall.exploreButton.isLocallyVisible())
    Swag.require(tall.actionRect(0).y > narrow.column.bottom() and narrow.places.y > tall.actionRect(1).bottom())
    Swag.require(tall.actionRect(0).x + ViewerHome.PlaceInset == narrow.column.x)
}

// Tab reaches the custom-drawn actions, recent tiles and places, and reveals an offscreen tile.
#test
{
    var host: Testing.HeadlessHost
    let home = homeWindow(ref host, false, height: 480).home
    home.resumeButton.setFocus()

    for action in home.actionTargets
    {
        host.keyPress(.Tab)
        Swag.require(action.hasVisibleFocus())
    }

    host.keyPress(.Tab)
    Swag.require(home.clearButton.hasVisibleFocus())
    for index in 1 until home.rows.count
    {
        host.keyPress(.Tab)
        Swag.require(home.rowTargets[index].hasVisibleFocus())
        Swag.require(home.rowRect(index).bottom() <= home.clientRect().bottom())
    }

    host.keyPress(.Tab)
    Swag.require(home.placeTargets[0].hasVisibleFocus() and home.placeShown(0))
    host.keyPress(.Tab, .Shift)
    Swag.require(home.rowTargets[home.rows.count - 1].hasVisibleFocus())
}

// Hovering a long tile caption runs the same finite name scroll as Explorer.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false, height: 900)
    let home   = window.home
    window.recent[1] = Path.combine(Env.getSpecialDirectory(.Temp), "A recent recording with a name much wider than its home tile.mkv")
    home.refresh()
    completeHomePreviews(ref host, home)
    host.setReducedMotion(false)

    let tile = home.pictureRect(1)
    let name = Math.Point{tile.horzCenter(), tile.bottom() + home.themeMetrics().fileTile_NameGap + 2}
    host.moveMouse(home.localToSurface(name))
    Swag.require(home.nameRow == 1 and home.nameTimer != null)
    host.tickTimer(home.nameTimer)
    Swag.require(home.nameTick > 0)

    host.moveMouse(home.localToSurface(home.layout().heroText.center()))
    Swag.require(home.nameTimer == null and home.nameTick == 0)
}

// A cached video can be shown at startup even after its source disappears.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 720)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let source = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-offline-%.mkv", Guid64.random()))
    discard expect File.writeAllText(source, "video source")
    defer catch File.delete(source)
    let key = expect ThumbnailCache.key(source)
    defer catch File.delete(key)
    var image = Image.create(32, 24, .RGBA8)
    image.fill(Color.fromRgb(255, 0, 0))
    expect ThumbnailCache.write(key, ref image, source)

    // Reading a preview made by an older version also records its offline reference.
    var preview: ExplorerPreview
    preview.path = source
    preview.start(ref host.surfaceWnd)
    preview.wait()
    Swag.require(preview.image.isValid() and not preview.service.ready)

    expect File.delete(source)
    window.recent.add(homeFixture("md/comprehensive.md"))
    window.recent.add(source)
    window.showEmpty(appStrings().ui_DropTitle)
    completeHomePreviews(ref host, window.home)
    Swag.require(window.home.rows[1].texture.isValid())
}

// A recent row stays visible while classification runs, then gives way to the file when it opens.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)
    var file   = String.from(window.home.rows[0].file)
    Path.normalize(ref file)

    window.queueFile(file.toString(), offerForgetMissing: true)
    Swag.require(window.home.isLocallyVisible())
    completeViewerWindowClassification(ref host, window)
    Swag.require(not window.home.isLocallyVisible() and Path.equals(window.openingFile.absoluteFileName, file),
                 Format.toString("Recent file % opened as %, home visible %", file, window.openingFile.absoluteFileName, window.home.isLocallyVisible()).toString())
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(window.currentFile, file) and window.currentView is Markdown.View)
    discard host.renderSettled(ref host.surfaceWnd)
}

// Opening Markdown from a recent home row adopts the primary window into a workspace scene and
// completes classification and reading before it takes the home away.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    let path = scopeTestFixturePath("md/comprehensive.md")
    workspace.primary.recent.add(path)
    workspace.primary.showEmpty(appStrings().ui_DropTitle)
    Swag.require(workspace.primary.home.rows.count == 1)

    // Use the native hit test, which skips disabled paint layers.
    let button = workspace.primary.home.resumeButton
    var point  = button.surfaceRect().center()
    let target = unwrap host.surfaceWnd.windowAt(point.x, point.y)
    Swag.require(target == button)
    host.surfaceWnd.surface!.surfaceToScreen(ref point)
    host.sendMouseEvent(target, .Pressed, point, .Left, .None)
    host.sendMouseEvent(target, .Released, point, .Left, .None)

    completeQueuedViewerFile(ref host, workspace.activeDocument())
    Swag.require(workspace.activeDocument().currentView is Markdown.View)
    let scene = unwrap workspace.scene()
    Swag.require(scene.views.count == 1)
    discard host.renderSettled(ref host.surfaceWnd)
}

// The pictures of a file on the home follow the choice made in its folder.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)
    let home   = window.home
    completeHomePreviews(ref host, home)
    let folder = Testing.tempFilePath("scope-artwork-", "")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    let file = Path.combine(folder, "film (1982).txt")
    discard expect File.writeAllText(file, "fixture")
    window.recent.clear()
    window.rememberRecent(file)
    home.refresh()
    completeHomePreviews(ref host, home)
    Swag.require(home.preview.path == file and home.preview.foundPoster)

    // The home already on screen asks again as soon as the setting changes.
    window.applyOnlineMedia(false, false)
    Swag.require(not home.previewsSettled())
    completeHomePreviews(ref host, home)
    Swag.require(not home.preview.foundPoster)
    window.applyOnlineMedia(true, false)
    completeHomePreviews(ref host, home)
    Swag.require(home.preview.foundPoster)

    window.privacy.rememberFolderView(ExplorerFolderState{path: folder, artwork: .Local})
    home.refresh()
    completeHomePreviews(ref host, home)
    Swag.require(home.preview.path == file and not home.preview.foundPoster)
}

// A film stands in the frame of a poster before its picture arrives, and the names of a line stay
// level. The shape given to the tiles of its folder wins over its name.
#test
{
    var host: Testing.HeadlessHost
    let window = homeWindow(ref host, false)
    let home   = window.home
    completeHomePreviews(ref host, home)
    window.recent.clear()
    window.recent.add("X:/other/notes.txt")
    window.recent.add("X:/films/First Film (1982).mkv")
    window.recent.add("X:/other/photo.png")
    window.onlineMovies = true
    home.refresh()
    Swag.require(home.rows[1].upright and not home.rows[0].upright and not home.rows[2].upright)
    let film  = home.pictureRect(1)
    let photo = home.pictureRect(2)
    Swag.require(film.height > film.width and photo.height < photo.width)
    Swag.require(film.width == photo.width and film.bottom() == photo.bottom())
    Swag.require(home.rowRect(1).bottom() == home.rowRect(2).bottom())

    window.privacy.rememberFolderView(ExplorerFolderState{path: "X:/films", forced: true, board: .Grid})
    window.privacy.rememberFolderView(ExplorerFolderState{path: "X:/other", forced: true, board: .Posters})
    home.refresh()
    Swag.require(not home.rows[1].upright and home.rows[0].upright and home.rows[2].upright)
    Swag.require(home.pictureRect(0).height > home.pictureRect(0).width)
    completeHomePreviews(ref host, home)
}
