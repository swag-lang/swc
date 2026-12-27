#global internal

using Core, Gui, Pixel, Viewers

// The room left on a volume belongs to the machine: pictures and counts must not depend on it.
#init
{
    g_ExplorerReadsFreeSpace = false
}

// Locates the fixtures for categorized viewer tests, with the separators of the paths Scope remembers.
func scopeTestFixtureDirectory(loc: Swag.SourceCodeLocation = #callerlocation)->String
{
    var result = Path.combine(testSourceRoot(loc), "fixtures")
    Path.normalize(ref result)
    return result
}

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
    let folder = privateReadingFolder("scope-fixture-")

    let bytes    = expect File.readAllBytes(scopeTestFixturePath(name, loc))
    let fileName = asName.count == 0 ? name : asName
    let result   = Path.combine(folder, Path.fileName(fileName) orelse fileName)
    discard expect File.writeAllBytes(result, bytes.toSlice())
    return result
}

// Deletes the private folder created for a fixture or a golden temporary file.
func discardIsolatedScopeFixture(file: string)
{
    var folder = Path.directoryName(file) orelse ""
    while Path.fileName(folder) == "reading" or Path.fileName(folder) == "library"
    {
        folder = Path.directoryName(folder) orelse ""
    }

    discard catch Directory.delete(folder, recurse: true)
}

// Makes a new empty folder whose last two names never change. A pane's top bar draws the path of
// its file, so a golden cannot show the random name that keeps one test apart from another.
func privateReadingFolder(prefix: string)->String
{
    let root = Testing.tempFilePath(prefix, "")
    expect Directory.create(root)
    let library = Path.combine(root, "library")
    expect Directory.create(library)
    let folder = Path.combine(library, "reading")
    expect Directory.create(folder)
    return folder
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
    Threading.waitUntil("the viewer to classify its file", func|host, window|()->bool
    {
        if window.pendingFile.isEmpty()
        {
            return true
        }

        // Classification can also be waiting for the previous viewer to retire.
        // Complete worker jobs and deliver the events that report their end before
        // advancing that transition; the new viewer starts its own work only after
        // pendingFile has been cleared. A video decoder retires on its own executor,
        // which the wait between two calls gives room to.
        Swag.drainWork()
        host.pump()
        if window.startupTimer
        {
            host.fireTimer(window.startupTimer)
        }

        return window.pendingFile.isEmpty()
    })
}

// Lets the text viewer's count end and its result reach the viewer, including a count it
// restarted because the interpretation changed meanwhile.
func completeTextStatistics(host: *Testing.HeadlessHost, view: *PlainText.Panel)
{
    Threading.waitUntil("the text statistics to settle", func|host, view|()->bool
    {
        view.statisticsTask.wait()
        host.pump()
        return not view.statisticsTask.isPending() and not view.statisticsTask.isDone()
    })
}

// Opens a member after cancelled previews have returned their reservations.
func openArchiveMember(host: *Testing.HeadlessHost, explorer: *Explorer, index: u64)
{
    explorer.grid.select(index)
    explorer.activate(index)
    completeArchiveMemberOpen(host, explorer)
}

func completeArchiveMemberOpen(host: *Testing.HeadlessHost, explorer: *Explorer)
{
    Threading.waitUntil("the archive member to open", func|host, explorer|()->bool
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

        if pending
        {
            host.pump()
        }

        return not pending
    })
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
// Waits for the check behind the caption's contents button, so an image never depends on its timing.
func completeContentsProbe(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    Threading.waitUntil("the contents button check to end", func|host, window|()->bool
    {
        if window.contentsProbe.load.started
        {
            window.contentsProbe.load.task.wait()
            host.pump()
        }

        return not window.contentsProbe.load.started
    })
}

// Delivers the ends of the work that a closed viewer still had, until the explorer is back.
//
// Each end asks the viewer to leave again, and leaving can end more work.
func completeViewerRetirement(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    Threading.waitUntil("the explorer to come back after the viewer retired", func|host, window|()->bool
    {
        if window.explorer?.isLocallyVisible() orelse false
        {
            return true
        }

        Swag.drainWork()
        host.pump()

        // A viewer whose work outlived the request is asked again by this timer.
        if window.startupTimer
        {
            host.fireTimer(window.startupTimer)
        }

        return window.explorer?.isLocallyVisible() orelse false
    })
}

// Delivers the ends of the work that a closed viewer still had, until its window is empty.
//
// Closing puts the empty window off while a viewer retires, however short its work: always call this before looking at
// the window.
func completeViewerClosing(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    for 4_096 where not window.pendingEmpty.isEmpty()
    {
        Swag.drainWork()
        host.pump()
        host.fireTimer(window.startupTimer)
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(window.pendingEmpty.isEmpty(), "the viewer did not retire")
}

func completeQueuedViewerFile(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    defer completeContentsProbe(host, window)
    completeViewerWindowClassification(host, window)

    Threading.waitUntil("the viewer to finish loading", func|host, window|()->bool => advanceViewerLoading(host, window))

    // The symbols of a source file arrive after its text, without holding it back.
    if window.currentView is Code.Panel
    {
        let view = assume cast(*Code.Panel, window.currentView)
        if view.symbolLoad.isPending()
        {
            completeViewerBackgroundLoad(host, ref view.symbolLoad)
        }
    }

    window.updateLoadingIndicator()
    expireViewerLoadingLinger(window)
    Threading.waitUntil("the reading position to be restored", func|host, window|()->bool
    {
        if not window.readingState.restoring or not (window.outgoingView or window.readingCover.isLocallyVisible())
        {
            return true
        }

        Swag.drainWork()
        host.pump()
        host.fireTimers()
        discard host.render(ref host.surfaceWnd)
        return false
    })

    Swag.require(not window.readingCover.isLocallyVisible())

    // Counts run beside the document and feed the information sheet and the status of the view.
    if window.currentView is PlainText.Panel
    {
        let view = assume cast(*PlainText.Panel, window.currentView)
        if view.statisticsTask.isPending()
        {
            completeTextStatistics(host, view)
        }
    }
    else if window.currentView is Code.Panel
    {
        let view = assume cast(*Code.Panel, window.currentView)
        Threading.waitUntil("the code statistics to settle", func|host, view|()->bool
        {
            if view.statisticsTask.isPending()
            {
                view.statisticsTask.wait()
                host.pump()
            }

            return not view.statisticsTask.isPending()
        })
    }

    // Pages of a PDF are decoded by workers that painting asks, after the document itself loaded.
    if window.currentView is PdfDocument.Panel
    {
        settlePdfPages(host, window, (assume cast(*PdfDocument.Panel, window.currentView)).pdfView)
    }
}

// One step of the loading of the viewer `window` shows, or true once nothing is left to load.
func advanceViewerLoading(host: *Testing.HeadlessHost, window: *ViewerWindow)->bool
{
    if window.activeChoiceIndex >= window.instances.count
    {
        return true
    }

    let instance = ref window.instances[window.activeChoiceIndex]
    if not instance.view or not instance.isLoading or not instance.isLoading()
    {
        return true
    }

    if window.choices[window.activeChoiceIndex].key == PlainText.ViewerKey
    {
        let view = assume cast(*PlainText.Panel, instance.view)
        completeTextReads(host, view)
        host.fireTimer(view.loadTimer)
        return false
    }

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
            return true
        }
    }

    // Every timer of the loading viewer fires, but not the one that lets the floating
    // commands go once the pointer rests: firing it would hide them only when the
    // viewer happened to be still loading at this point, which is a race, not a state.
    let lingering = window.viewerBarTimer != null
    window.stopTimer(ref window.viewerBarTimer)
    host.fireTimers()
    if lingering and not window.viewerBarTimer
    {
        window.viewerBarTimer = window.addTimer(ViewerWindow.ViewerBarLinger)
    }

    return false
}

// Paints until the pages the viewport reaches are decoded, flattened and rasterized: painting asks
// for them, and only a later frame shows what a worker finished.
func settlePdfPages(host: *Testing.HeadlessHost, window: *ViewerWindow, view: *Gui.PdfView)
{
    Threading.waitUntil("the PDF pages of the viewport to be painted", func|host, window, view|()->bool
    {
        discard host.render(window)
        if view.isSettled()
        {
            return true
        }

        host.pump()
        return false
    })
}

// Delivers worker results and fires the timers until `loading` answers false.
func completeLoading(host: *Testing.HeadlessHost, what: string, loading: func||()->bool)
{
    Threading.waitUntil(what, func|host, ref loading|()->bool
    {
        if not loading()
        {
            return true
        }

        Swag.drainWork()
        host.pump()
        host.fireTimers()
        return not loading()
    })
}

// Lets the headings of `outline` be read and listed: its picture depends on neither.
func settleOutline(host: *Testing.HeadlessHost, outline: *DocumentOutline)
{
    Threading.waitUntil("the outline headings to be listed", func|host, outline|()->bool
    {
        if outline.rowTimer
        {
            host.fireTimer(outline.rowTimer)
        }

        if outline.load.isPending()
        {
            outline.load.task.wait()
        }

        host.pump()
        host.fireTimers()
        return not outline.load.isPending() and not outline.preparing and not outline.rowTimer
    })
}

// Fires the watch timer of `window` until the reading position is restored.
func completeReadingRestore(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    Threading.waitUntil("the reading position to be restored", func|host, window|()->bool
    {
        if not window.readingState.restoring
        {
            return true
        }

        Swag.drainWork()
        host.pump()
        host.fireTimer(window.fileWatchTimer)
        return not window.readingState.restoring
    })
}

// Fires the search timer of `window` until the search ends, however long its reads take.
func drainViewerSearch(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    Threading.waitUntil("the viewer search to end", func|host, window|()->bool
    {
        if not window.searchTimer
        {
            return true
        }

        host.fireTimer(window.searchTimer)
        return not window.searchTimer
    })
}

// Ends the listing of `explorer` and then every pass it left behind, so its picture is final.
func completeExplorerCapture(host: *Testing.HeadlessHost, explorer: *Explorer)
{
    completeExplorer(host, explorer)
    settleExplorer(host, explorer.window, explorer)
}

// Lets every job of `explorer` end and reach the page: the listing, the details, the previews the
// painted tiles ask for, the folder tree and the places. A picture of an explorer taken before this
// shows whatever the workers happened to have finished.
func settleExplorer(host: *Testing.HeadlessHost, window: *ViewerWindow, explorer: *Explorer)
{
    Threading.waitUntil("the explorer to finish its work", func|host, window, explorer|()->bool
    {
        // Sampled before delivering: a job ending afterwards is delivered by the next pass.
        let idle = not explorer.hasPendingWork()
        Swag.drainWork()
        host.pump()
        discard host.render(window)
        return idle and not explorer.hasPendingWork()
    })
}

// Completes queued text reads at the GUI publication boundary, including superseded requests.
func completeTextReads(host: *Testing.HeadlessHost, view: *PlainText.Panel)
{
    Threading.waitUntil("the text reads to end", func|host, view|()->bool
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
            return true
        }

        return false
    })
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
func createFramedViewerWindow(host: *Testing.HeadlessHost, light: bool, width = 960, height = 600, fallbackFaces: [..] const (*const TypeFace) = [])->*ViewerWindow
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
func openFramedViewerWindow(host: *Testing.HeadlessHost, fileName: string, light: bool, width = 960, height = 600, fallbackFaces: [..] const (*const TypeFace) = [])->*ViewerWindow
{
    let window = createFramedViewerWindow(host, light, width, height, fallbackFaces)
    window.openFile(fileName)
    completeQueuedViewerFile(host, window)
    window.applyLayout()
    return window
}

// Gives the information dates that do not follow the checkout: a fixed change, and no creation or
// access time.
func pinInformationDates(window: *ViewerWindow)
{
    window.information.entry.modified = "2026-01-01 12:00"
    window.fileWatch.current.info.creationTime   = {}
    window.fileWatch.current.info.lastAccessTime = {}
}

// Lets the model viewer apply the pointer actions waiting for a pick.
func finishModelNavigation(host: *Testing.HeadlessHost, view: *Viewers.Model.ModelView)
{
    Threading.waitUntil("the model pointer actions to be applied", func|host, view|()->bool
    {
        if view.pointerNavigation.isEmpty()
        {
            return true
        }

        host.runFrames(1)
        return view.pointerNavigation.isEmpty()
    })
}

// Gives a golden a stable visible filename in a new private folder.
// Use [[discardIsolatedScopeFixture]] to remove its file and folder.
func goldenTempFile(name: string)->String => Path.combine(privateReadingFolder("scope-golden-"), name)

// Also paints the initial frame for tests that inspect rendered content or its caches.
func framedViewerWindow(host: *Testing.HeadlessHost, fileName: string, light: bool, width = 960, height = 600, fallbackFaces: [..] const (*const TypeFace) = [])->*ViewerWindow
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

    // A page fitted to the window is filtered by a worker, which the first paint starts.
    host.settleAnimations(window)
    Swag.drainWork()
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

// Waits for the render thread of `view` to present at least `frames` images.
func showModelFrame(host: *Testing.HeadlessHost, window: *ViewerWindow, view: *Viewers.Model.ModelView, frames = 1_u64)->Pixel.Image
{
    // Two frames can be on their way: one asked for from now on is the first to show what the test just changed.
    let asked = frames > view.framesShown ? view.requestedFrame : 0_u64
    discard host.render(window)
    Threading.waitUntil("the model view to present its frames", func|host, view, frames, asked|()->bool
    {
        if view.framesShown >= frames and view.collectedFrame > asked
        {
            return true
        }

        host.runFrames(1)
        return view.framesShown >= frames and view.collectedFrame > asked
    })

    Swag.require(view.texture.isValid())
    return host.render(window)
}
