#global internal

using Core, Gui, Pixel, Video, Viewers

// The room left on a volume belongs to the machine: pictures and counts must not depend on it.
#init
{
    g_ExplorerReadsFreeSpace = false
}

func writeReloadFile(fileName, text: string)
{
    var file = expect File.openWrite(fileName)
    discard expect file.write(text)
}

func pollFileWatch(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    host.fireTimer(window.fileWatchTimer)
    if window.fileWatch.load.started
    {
        window.fileWatch.load.task.wait()
    }

    host.fireTimer(window.fileWatchTimer)
}

// Locates the fixtures for categorized viewer tests.
func scopeTestFixtureDirectory(loc: Swag.SourceCodeLocation = #callerlocation)->String => Path.combine(testSourceRoot(loc), "fixtures")

// Resolves a fixture by its extension folder and descriptive filename.
func scopeTestFixturePath(name: string, loc: Swag.SourceCodeLocation = #callerlocation)->String => Path.combine(scopeTestFixtureDirectory(loc), name)

// Copies a fixture into a folder of its own, using `asName` when supplied.
//
// A viewer that walks the folder of the file it opens shows how many siblings it found. Opened
// from the fixture directory, that count moves with every fixture it gains, so a picture
// recorded there goes stale without any change in what it shows. The caller deletes the folder
// with [[discardIsolatedScopeFixture]].
func isolatedScopeFixture(name: string, loc: Swag.SourceCodeLocation = #callerlocation, asName: string = "")->String
{
    let folder = Testing.tempFilePath("scope-fixture-", "")
    expect Directory.create(folder)

    let bytes    = expect File.readAllBytes(scopeTestFixturePath(name, loc))
    let fileName = asName.count == 0 ? name : asName
    let result   = Path.combine(folder, Path.fileName(fileName) orelse fileName)
    discard expect File.writeAllBytes(result, bytes.toSlice())
    return result
}

// Deletes the folder [[isolatedScopeFixture]] created for `file`.
func discardIsolatedScopeFixture(file: string)
{
    discard catch Directory.delete(Path.directoryName(file) orelse "", recurse: true)
}

// Compares an image against the application's viewer goldens.
func assertScopeImageGolden(image: *const Pixel.Image, name: string)
{
    Pixel.Testing.assertImageGolden(image, name)
}

// Verifies that an information-band control keeps its breathing room outside its own frame.
func assertViewerInfoButton(button: *IconButton, width = Viewer.ZoomButtonWidth)
{
    Swag.require(button.position.width == width)
    Swag.require(button.margin.x == button.themeMetrics().action_Gap)
    Swag.require(button.margin.z == 0)
}

// The foot of a viewer test, as the window builds it: a band the commands stand on, and the line
// of readings under it.
struct TestViewerFoot
{
    commands: *Wnd
    readings: *ViewerReadingLine
}

// Builds the foot of a viewer test in `parent`.
func createTestViewerFoot(parent: *Wnd)->TestViewerFoot
{
    var result: #returntype
    with result.readings = ViewerReadingLine.create(parent)
    {
        .dockStyle = .Bottom
    }

    with result.commands = Wnd.create!{Wnd}(parent, {0, 0, 0, ViewerWindow.BarHeight})
    {
        .dockStyle = .Bottom
    }

    return result
}

// Lays `group` on the commands band at its preferred width, as the window's floating bar does.
func standTestCommands(foot: TestViewerFoot, group: *Wnd)
{
    let room  = foot.commands.clientRect().width
    let width = group.preferredSize.x > 0 ? Math.min(group.preferredSize.x, room) : room
    group.dockStyle = .None
    group.setPosition(Math.Rectangle{0, 0, width, group.position.height}, computeLayout: false)
    group.applyLayout()
}

// Wraps one synthetic creation callback in the descriptor shape the host works with.
func testViewerPlugin(create: Viewer.PluginCreate)->Viewer.Plugin
{
    with var result: #returntype
    {
        .key    = "test"
        .create = create
    }

    return result
}

// Creates one plugin through the same host API used by the application window.
func openTestViewer(plugin: Viewer.Plugin, contentParent: *Wnd, fileName: string, commandParent: maybe *Wnd = null, actionParent: maybe *Wnd = null, infoParent: maybe *Wnd = null, icon: Icon = {}, services: Viewer.HostServices = {}, waitForText = true)->ViewerSession
{
    var result: #returntype
    if plugin.attach
    {
        plugin.attach(contentParent.app())
    }

    with var pluginHost: ViewerPluginHost
    {
        .thumbnail       = false
        .embedded        = false
        .session         = ref result
        .documentParent  = contentParent
        .sidePanelParent = contentParent
        .sideSplitter    = null
        .sidePaneIndex   = 1
        .actionParent    = actionParent orelse contentParent
        .infoParent      = infoParent orelse contentParent
        .commandParent   = commandParent orelse contentParent
        .sourceFileName  = fileName
        .pluginIcon      = icon
        .hostServices    = services
        .window          = null
    }

    let host: Viewer.Host = ref pluginHost
    plugin.create(host)
    if waitForText and plugin.key == PlainText.ViewerKey and result.view
    {
        let view = assume cast(*PlainText.Panel, result.view)
        if view.read.started
        {
            view.read.task.wait()
            Swag.require(not view.read.failed, view.read.error)
            view.loadNextChunk()
        }
    }

    return result
}

// Collects every match a viewer answers for, polling one that reads its document in the background.
func collectViewerMatches(collect: Viewer.CollectSearchMatches, text: string, matches: *Array!{Viewer.SearchMatch})
{
    var progress = 0_u64
    while not collect(text, {}, ref progress, matches)
    {
        Threading.Thread.sleep(1_ms)
    }
}

// Completes a viewer worker deterministically, then lets the headless GUI deliver the event that
// publishes its result. A result already delivered by an earlier pump is left as it is.
func completeViewerBackgroundLoad!{T}(host: *Testing.HeadlessHost, load: *T)
{
    load.task.wait()
    host.pump()
    Swag.require(not load.isPending())
}

// Ages the current wait past the delay the activity mark waits for, and lets the window decide again.
func expireViewerLoadingDelay(window: *ViewerWindow)
{
    Swag.require(window.loadingWantedSince != 0)
    window.loadingWantedSince = 1
    window.updateLoadingIndicator()
}

// Ages the shown activity mark past its minimum visible time, and lets the window decide again.
//
// A wait that ended before the mark could linger has nothing to age; the call is then harmless.
func expireViewerLoadingLinger(window: *ViewerWindow)
{
    if not window.loadingShownSince
    {
        return
    }

    window.loadingShownSince = 1
    window.updateLoadingIndicator()
}

// Completes file classification without waiting for the selected viewer's own background work.
func completeViewerWindowClassification(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    var watch: Time.Stopwatch
    watch.start()
    while not window.pendingFile.isEmpty() and watch.elapsedMilliseconds() < 5_000
    {
        // Classification can also be waiting for the previous viewer to retire.
        // Complete worker jobs and deliver the events that report their end before
        // advancing that transition; the new viewer starts its own work only after
        // pendingFile has been cleared.
        Swag.drainWork()
        host.pump()

        if window.startupTimer
        {
            host.fireTimer(window.startupTimer)
        }
        else if window.awaitingRetirement
        {
            // A video decoder retires on its own executor, outside the shared worker pool.
            Threading.Thread.sleep(1_ms)
        }
    }

    Swag.require(window.pendingFile.isEmpty())
}

// Lets the text viewer's count end and its result reach the viewer, including a count it
// restarted because the interpretation changed meanwhile.
func completeTextStatistics(host: *Testing.HeadlessHost, view: *PlainText.Panel)
{
    for 8
    {
        view.statisticsTask.wait()
        host.pump()
        if not view.statisticsTask.isPending() and not view.statisticsTask.isDone()
        {
            return
        }
    }

    Swag.require(false, "text statistics did not settle")
}

// Opens a member after cancelled previews have returned their reservations.
func openArchiveMember(host: *Testing.HeadlessHost, explorer: *Explorer, index: u64)
{
    explorer.grid.select(index)
    explorer.activate(index)
    for 16
    {
        let waitingForPreviews = explorer.pendingOpen != Swag.U64.Max
        var pending = waitingForPreviews
        for preview in explorer.previews where preview.started and
                                               (preview.opening or
                                                (waitingForPreviews and
                                                 preview.generation != explorer.generation and
                                                 not preview.archivePath.isEmpty()))
        {
            preview.task.wait()
            pending = true
        }

        if not pending
        {
            return
        }

        host.pump()
    }

    Swag.require(false, "archive member opening did not settle")
}

func viewerLoadTimeout(window: *ViewerWindow)->String
{
    var reason = Format.toString("Viewer '%' timed out with pending % and restoring %", window.currentFile, not window.pendingFile.isEmpty(), window.readingState.restoring)
    for instance, index in window.instances where not instance.failureReason.isEmpty()
    {
        reason.append(Format.toString(". Viewer '%' reported %", window.choices[index].key, instance.failureReason))
    }

    if window.currentView is Model.ModelView as view
    {
        let progress = view.readLoadingProgress()
        reason.append(Format.toString(". Model loading phase % %, frames shown %, frames painted %, failure % %",
                                      progress.phase,
                                      progress.detail,
                                      view.framesShown,
                                      view.paintedFrames,
                                      view.failure.kind,
                                      view.failure.detail))
        if view.view
        {
            let frameFailure = view.view.frameFailure()
            if not frameFailure.isEmpty()
            {
                reason.append(Format.toString(". Renderer reported %", frameFailure))
            }
        }
    }

    return #move reason
}

// Completes file classification, then the selected viewer's own loading, and lets the activity mark go.
func completeQueuedViewerFile(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    completeViewerWindowClassification(host, window)

    var steps = 0_u32
    while window.activeChoiceIndex < window.instances.count and steps < 4_096
    {
        let instance = ref window.instances[window.activeChoiceIndex]
        if not instance.view or not instance.isLoading or not instance.isLoading()
        {
            break
        }

        if window.choices[window.activeChoiceIndex].key == PlainText.ViewerKey
        {
            let view = assume cast(*PlainText.Panel, instance.view)
            completeTextReads(host, view)
            host.fireTimer(view.loadTimer)
        }
        else
        {
            // The end of background work arrives as an event; deliver it before firing the
            // timers, which include the slideshow pace of a picture that is already shown.
            Swag.drainWork()
            if instance.view is Viewers.Model.ModelView
            {
                // The model's first rendered image is collected on the frame clock.
                host.runFrames(1)
            }
            else
            {
                host.pump()
            }

            if window.activeChoiceIndex < window.instances.count
            {
                let current = ref window.instances[window.activeChoiceIndex]
                if not current.view or not current.isLoading or not current.isLoading()
                {
                    break
                }
            }

            // Every timer of the loading viewer fires, but not the one that lets the floating
            // commands go once the pointer rests: firing it would hide them only when the
            // viewer happened to be still loading at this point, which is a race, not a state.
            Threading.Thread.sleep(1_ms)
            let lingering = window.viewerBarTimer != null
            window.stopTimer(ref window.viewerBarTimer)
            host.fireTimers()
            if lingering and not window.viewerBarTimer
            {
                window.viewerBarTimer = window.addTimer(ViewerWindow.ViewerBarLinger)
            }
        }

        steps += 1
    }

    if steps >= 4_096
    {
        Swag.require(false, viewerLoadTimeout(window))
    }

    window.updateLoadingIndicator()
    expireViewerLoadingLinger(window)
    for 64 where window.readingState.restoring and (window.outgoingView or window.readingCover.isLocallyVisible())
    {
        Swag.drainWork()
        host.pump()
        host.fireTimers()
        discard host.render(ref host.surfaceWnd)
    }

    Swag.require(not window.readingCover.isLocallyVisible())
}

// Pauses a film on one decoded picture so load speed cannot choose the photographed frame.
func pinVideoFrame(view: *Film.Panel, index: u64)
{
    var attempts: u32
    while (not view.openFinished or not view.hasFrame or view.awaitingFrame) and attempts < 5_000
    {
        Threading.Thread.sleep(1_ms)
        view.updatePlayback()
        attempts += 1
    }

    Swag.require(view.openFinished and view.hasFrame and not view.awaitingFrame)
    if view.playing
    {
        view.togglePlayback()
    }

    Swag.require(view.showFrame(index))

    attempts = 0
    while view.awaitingFrame and attempts < 5_000
    {
        Threading.Thread.sleep(1_ms)
        view.updatePlayback()
        attempts += 1
    }

    Swag.require(not view.awaitingFrame and view.frameIndex == index)
    view.elapsed = index == 0 ? 0 : view.frameSeconds(index)
    view.refreshTime()
    view.timeline.setValueWithoutGesture(cast(f32, view.elapsed))
    Swag.require(not view.playing and view.frameIndex == index)
}

// Completes queued text reads at the GUI publication boundary, including superseded requests.
func completeTextReads(host: *Testing.HeadlessHost, view: *PlainText.Panel)
{
    for 64
    {
        if view.read.started
        {
            view.read.task.wait()
        }

        view.loadNextChunk()
        discard host.render(view)
        view.updateEstimatedHeight()
        if not view.read.started and not view.pendingSeek and not view.needsMore()
        {
            view.windowLineCount.wait()
            host.pump()
            return
        }
    }

    Swag.require(false, "text loading did not settle")
}

// One file of a stored ZIP archive that a test writes.
struct StoredZipFile
{
    name:  string
    bytes: [..] const u8
}

private func appendZipU16(bytes: *Array!{u8}, value: u16)
{
    bytes.add(cast #bit (u8, value))
    bytes.add(cast #bit (u8, (value >> 8)))
}

private func appendZipU32(bytes: *Array!{u8}, value: u32)
{
    appendZipU16(bytes, cast #bit (u16, value))
    appendZipU16(bytes, cast #bit (u16, (value >> 16)))
}

// Returns a ZIP archive holding `files` uncompressed and in order, with UTF-8 names.
func storedZipBytes(files: [..] const StoredZipFile)->Array!{u8}
{
    var result:  #returntype
    var crcs:    Array!{u32}
    var offsets: Array!{u32}
    for file in files
    {
        let crc = Hash.Crc32.compute(file.bytes)
        crcs.add(crc)
        offsets.add(cast(u32, result.count))
        appendZipU32(ref result, 0x04034B50)
        appendZipU16(ref result, 20)
        appendZipU16(ref result, 1 << 11)
        appendZipU16(ref result, 0)
        appendZipU16(ref result, 0)
        appendZipU16(ref result, 0)
        appendZipU32(ref result, crc)
        appendZipU32(ref result, cast(u32, file.bytes.count))
        appendZipU32(ref result, cast(u32, file.bytes.count))
        appendZipU16(ref result, cast(u16, file.name.count))
        appendZipU16(ref result, 0)
        result.add(cast([..] const u8, file.name))
        result.add(file.bytes)
    }

    // The central directory repeats each local header and records where it starts.
    let directoryAt = result.count
    for file, index in files
    {
        appendZipU32(ref result, 0x02014B50)
        appendZipU16(ref result, 20)
        appendZipU16(ref result, 20)
        appendZipU16(ref result, 1 << 11)
        appendZipU16(ref result, 0)
        appendZipU16(ref result, 0)
        appendZipU16(ref result, 0)
        appendZipU32(ref result, crcs[index])
        appendZipU32(ref result, cast(u32, file.bytes.count))
        appendZipU32(ref result, cast(u32, file.bytes.count))
        appendZipU16(ref result, cast(u16, file.name.count))
        appendZipU16(ref result, 0)
        appendZipU16(ref result, 0)
        appendZipU16(ref result, 0)
        appendZipU16(ref result, 0)
        appendZipU32(ref result, 0)
        appendZipU32(ref result, offsets[index])
        result.add(cast([..] const u8, file.name))
    }

    let directorySize = result.count - directoryAt
    appendZipU32(ref result, 0x06054B50)
    appendZipU16(ref result, 0)
    appendZipU16(ref result, 0)
    appendZipU16(ref result, cast(u16, files.count))
    appendZipU16(ref result, cast(u16, files.count))
    appendZipU32(ref result, cast(u32, directorySize))
    appendZipU32(ref result, cast(u32, directoryAt))
    appendZipU16(ref result, 0)
    return result
}

// The failure text a viewer shows: the plain statement, then the technical detail.
func failureShape(statement, detail: string)->String => Format.toString("%\n\n%", statement, detail)

// Gives the test surface the frame of the shipped one, its strip over the top of the window, so a
// picture of the window stands where the application puts it; the shadow and the corner are left
// out of the photograph.
func shipFrame(host: *Testing.HeadlessHost)
{
    host.surface.updateFlags(SurfaceFlags.StandardWindow | SurfaceFlags.NoShadow)
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
}

// Builds the shipped frame at the test viewport, ready to open a document.
func createFramedViewerWindow(host: *Testing.HeadlessHost, light: bool, width = 960, height = 600, fallbackFaces: [..] const (*TypeFace) = [])->*ViewerWindow
{
    // A new window opens models as a first run of Scope does, with the factory settings.
    Viewers.Model.g_ModelMemory = {}
    host.setup(width, height)
    if fallbackFaces.count
    {
        host.app.renderer.fontCache().setFallbackTypeFaces(fallbackFaces, false)
    }

    host.surface.updateFlags(SurfaceFlags.StandardWindow | SurfaceFlags.NoShadow)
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
    window.applyTheme(cast(u32, light ? AppearanceTheme.Light : AppearanceTheme.Dark))
    return window
}

// Opens `fileName` in the shipped frame and lets the viewer finish loading.
func openFramedViewerWindow(host: *Testing.HeadlessHost, fileName: string, light: bool, width = 960, height = 600, fallbackFaces: [..] const (*TypeFace) = [])->*ViewerWindow
{
    let window = createFramedViewerWindow(host, light, width, height, fallbackFaces)
    window.openFile(fileName)
    completeQueuedViewerFile(host, window)
    window.applyLayout()
    return window
}

// Lets the model viewer apply the pointer actions waiting for a pick.
func finishModelNavigation(host: *Testing.HeadlessHost, view: *Viewers.Model.ModelView)
{
    for 500 where not view.pointerNavigation.isEmpty()
    {
        Threading.Thread.sleep(2_ms)
        host.runFrames(1)
    }

    Swag.require(view.pointerNavigation.isEmpty())
}

// Also paints the initial frame for tests that inspect rendered content or its caches.
// A temporary file with a fixed name, for a golden whose window shows the name it opened: the
// picture must not change with a random suffix. Each test deletes the file it wrote.
func goldenTempFile(name: string)->String
{
    // Each file gets a folder of its own: the lens and Explorer list the neighbours of a file,
    // and the files other tests leave in the shared temporary folder would show in the picture.
    let random = Testing.tempFilePath("", "")
    let folder = Path.combine(Path.directoryName(random) orelse "", Format.toString("golden-%", name))
    if not Directory.exists(folder)
    {
        catch Directory.create(folder)
    }

    return Path.combine(folder.toString(), name)
}

func framedViewerWindow(host: *Testing.HeadlessHost, fileName: string, light: bool, width = 960, height = 600, fallbackFaces: [..] const (*TypeFace) = [])->*ViewerWindow
{
    let window = openFramedViewerWindow(host, fileName, light, width, height, fallbackFaces)
    host.settleAnimations(window, 4)
    return window
}

// Returns the module's test root from any test category or helper.
func testSourceRoot(loc: Swag.SourceCodeLocation = #callerlocation)->String
{
    var directory = Path.directoryName(loc.fileName)
    while directory != null
    {
        if Path.fileName(directory) == "tests"
        {
            return directory
        }

        directory = Path.directoryName(directory)
    }

    Swag.require(false, "test source is outside tests")
    return ""
}

// Each viewer in the window the application ships, at the size of its picture, so its golden is
// judged whole against the picture of the charter.
func picturedViewer(fileName: string, light: bool, golden: string, width = 960, height = 600)
{
    var host: Testing.HeadlessHost
    let window  = openFramedViewerWindow(ref host, fileName, light, width, height)
    let viewKey = window.choices[window.activeChoiceIndex].key
    if viewKey == "image"
    {
        let view = assume cast(*Picture.Panel, window.currentView)
        if view.imageView.movie.isAnimated()
        {
            view.imageView.setPaused(true)
            view.imageView.setFrameIndex(0)
            view.refreshFrame()
            Swag.require(view.imageView.movie.isPaused and view.imageView.movie.frameIndex == 0)
        }

        // The picture's rank belongs to this scenario, not to the growing fixture directory.
        window.siblings.clear()
        window.siblings.add(window.currentFile)
        window.siblings.add(picturedFixture("png/title.png"))
        window.siblingIndex  = 0
        window.siblingsDirty = false
        window.updateFileInfo(view.shownDetails())
        Swag.require(window.siblings.count == 2 and window.siblingIndex == 0)
    }
    else
    {
        isolateScopeFileSequence(window)
    }

    photographViewer(ref host, window, golden)
}

// Document captures do not inherit neighboring fixtures from their shared format folder.
func isolateScopeFileSequence(window: *ViewerWindow)
{
    window.siblings.clear()
    window.siblings.add(window.currentFile)
    window.siblingIndex  = 0
    window.siblingsDirty = false
    window.updateFileInfo(window.instances[window.activeChoiceIndex].details)
    Swag.require(window.siblings.count == 1 and window.siblingIndex == 0)
}

// Opens `fileName` in the viewer named `key` rather than the one it opens in.
func picturedWindowAs(host: *Testing.HeadlessHost, fileName, key: string, light: bool)->*ViewerWindow
{
    let window = openFramedViewerWindow(host, fileName, light)
    for choice, index in window.choices where choice.key == key
    {
        window.selectViewer(cast(u32, index))
        break
    }

    completeQueuedViewerFile(host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == key)
    return window
}

// Photographs `window` at rest.
func photographViewer(host: *Testing.HeadlessHost, window: *ViewerWindow, golden: string)
{
    window.applyLayout()
    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, golden)
}

func picturedFixture(name: string)->String => scopeTestFixturePath(name, #curlocation)

// Selects the named popup row when several rows share the same command identifier.
func clickScopeContextRadiusWhenShown(host: *Testing.HeadlessHost, radius: u64)
{
    host.app.sigFrame += func|host, radius|(_)
    {
        if let menu = host.capturedPopupMenu()
        {
            let title = Format.toString(appStrings().ui_SearchResultContextRadius, radius)
            for item in menu.items where item and item.name == title and not item.hidden and not item.disabled
            {
                let client = menu.clientRect()
                var point  = menu.localToSurface(Math.Point{client.horzCenter(), item.pos + item.size * 0.5})
                menu.surface!.surfaceToScreen(ref point)
                host.click(point)
                return
            }
        }
    }
}
