#global private

using Core, Gui, Pixel, Audio, Swagscope.Viewers

// Waits for the requested viewer and its optional artwork without depending on scheduler order.
internal func completeInformation(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    Threading.waitUntil("the information sheet to settle", func|host, window|()->bool
    {
        window.information.request()
        Swag.drainWork()
        host.pump()
        let source = window.information
        let viewer: maybe Viewer.Embedded = source.viewer
        if not source.preview.started and
           not source.extractionTimer and
           (not viewer or not viewer.isLoading())
        {
            window.refreshInformation()
            return true
        }

        host.fireTimers()
        return false
    })
}

private func informationPages(window: *ViewerWindow)->Array!{String}
{
    var result: #returntype
    window.infoSheet.selectPage(0)
    result.add(window.infoSheet.text())
    if window.information.hasMediaSelection()
    {
        window.infoSheet.selectPage(1)
        result.add(window.infoSheet.text())
    }

    return result
}

// Explorer and a direct open use the corresponding viewer's complete information, page for page.
func assertInformationParity(name: string)
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    let file = scopeTestFixturePath(name)
    var explored: Array!{String}
    scope
    {
        var host: Testing.HeadlessHost
        host.setup(960, 680)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.onlineMovies = false
        window.onlineMusic  = false
        let explorer = Explorer.create(window.documentPanel, window)
        window.explorer       = explorer
        window.explorerActive = true
        let info = expect File.info(file)
        explorer.listing.path = unwrap Path.directoryName(file)
        explorer.entries.add({name: Path.fileName(file) orelse "", path: file, size: info.size,
                              modified: info.lastWriteTime.toString(.DateTimeIsoHm)})
        explorer.fill()
        explorer.show()
        explorer.selected = 0
        window.toggleInformation()
        completeInformation(ref host, window)
        window.refreshInformation()
        window.information.describe(window.infoSheet, includeAction: false)
        explored = informationPages(window)
        if name == "mp4/glint-aac-mjpeg.mp4"
        {
            Swag.require(explored.count == 2 and Utf8.contains(explored[1], "Frame rate"))
            Swag.require(Utf8.contains(explored[1], "Audio"))
            let panel = assume cast(*Viewers.Film.Panel, window.information.viewer!.currentView)
            Swag.require(not panel.playing and
                         not panel.autoPlayPending and
                         not panel.audioEngineAcquired and
                         panel.voice == null)
        }
    }

    scope
    {
        var host: Testing.HeadlessHost
        host.setup(960, 680)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.onlineMovies = false
        window.onlineMusic  = false
        window.openFile(file, remember: false)
        completeQueuedViewerFile(ref host, window)
        window.toggleInformation()
        completeInformation(ref host, window)
        let opened = informationPages(window)
        Swag.require(opened.count == explored.count, name)
        for page in opened.count
        {
            Swag.require(opened[page] == explored[page], Format.toString("%\nExplorer:\n%\nViewer:\n%", name, explored[page], opened[page]))
        }
    }
}

#test { assertInformationParity("txt/comprehensive.txt") }
#test { assertInformationParity("png/title.png") }
#test { assertInformationParity("wav/pacman-beginning.wav") }
#test { assertInformationParity("mp3/sample.mp3") }
#test { assertInformationParity("flac/sample.flac") }
#test { assertInformationParity("mp4/glint-aac-mjpeg.mp4") }

// A direct open uses cached online media without any Explorer, and exposes the online options.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    let folder = Testing.tempFilePath("scope-movie-information-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let file = Path.combine(folder, "Glint (2024).mp4")
    expect File.duplicate(file, scopeTestFixturePath("mp4/glint-aac-mjpeg.mp4"))

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = true
    window.onlineMusic  = true
    let settings = ThumbnailSettings.capture(window)
    let key      = expect ThumbnailCache.key(file, settings: ThumbnailSettings.cacheIdentity(settings, file))
    defer discard catch File.delete(key)

    var artwork = Image.create(32, 48, .RGB8)
    let movie   = OnlineMovie{title: "Glint", overview: "A cached film synopsis"}
    movie.label(ref artwork)
    expect ThumbnailCache.write(key, ref artwork)
    window.openFile(file, remember: false)
    completeQueuedViewerFile(ref host, window)
    window.toggleInformation()
    completeInformation(ref host, window)
    Swag.require(window.explorer == null)
    Swag.require(Utf8.contains(window.infoSheet.text(), "A cached film synopsis"))
    window.infoSheet.selectPage(1)
    Swag.require(Utf8.contains(window.infoSheet.text(), "Frame rate"))
    Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.OnlineMovies).hidden)
    Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.OnlineMusic).hidden)
    Swag.require(window.runCommand(ViewerCommands.OnlineMovies))
    completeInformation(ref host, window)
    window.infoSheet.selectPage(0)
    Swag.require(not window.onlineMovies and not Utf8.contains(window.infoSheet.text(), "A cached film synopsis"))
    window.toggleInformation()
    Swag.require(not window.infoSheet.isLocallyVisible())
}

// The panel keeps the same bounds across content, pages, languages and palettes, docked or floating.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    for language in [ReferenceLanguage, "fr"]
    {
        var host: Testing.HeadlessHost
        host.setup(960, 680, 1.5)
        registerAppStrings(ref host.app.resources)
        discard expect host.app.setLanguage(language)
        defer discard catch host.app.setLanguage(ReferenceLanguage)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.onlineMovies = false
        window.openFile(Path.combine(testSourceRoot(#curlocation), "fixtures", "mp4/glint-aac-mjpeg.mp4"), remember: false)
        completeQueuedViewerFile(ref host, window)

        // The first picture is decoded away from the shared workers, and the film opens with it.
        Threading.waitUntil("the film to open with its first picture", func|host = ref host, window|()->bool
        {
            host.pump()
            host.fireTimers()
            return not window.currentFile.isEmpty()
        })

        Swag.require(not window.currentFile.isEmpty())
        window.concealViewerBar()
        window.toggleInformation()
        host.pump()
        window.applyLayout()
        window.layoutFloatingParts()
        let sheet  = window.infoSheet
        let bounds = sheet.surfaceRect()
        let area   = window.documentArea()
        let inset  = window.themeMetrics().floating_Inset
        Swag.require(sheet.docked and bounds.y == window.documentHost.surfaceRect().y + window.stripInset())
        Swag.require(window.documentPanel.surfaceRect().right() <= bounds.x)
        window.revealViewerBar()
        Swag.require(sheet.surfaceRect() == bounds and window.documentArea() == area)
        window.concealViewerBar()
        Swag.require(sheet.surfaceRect() == bounds)
        sheet.selectPage(1)
        Swag.require(sheet.surfaceRect() == bounds)
        for _ in 40
        {
            sheet.addText("A paragraph that makes the information scroll.")
        }

        Swag.require(sheet.surfaceRect() == bounds)
        host.theme.setLight()
        host.notify(.ThemeChanged)
        window.applyLayout()
        Swag.require(sheet.surfaceRect() == bounds)
        let viewport = host.surface.position
        window.setFullScreen(true)
        host.surface.showNormalAt(viewport)
        host.pump()
        window.applyLayout()
        window.revealViewerBar()
        window.layoutFloatingParts()
        Swag.require(not sheet.docked and sheet.position.y == window.documentArea().y + inset)
        Swag.require(sheet.position.bottom() + inset <= window.viewerBar.position.y)
        let fullScreenArea = window.documentArea()
        window.closeInformation()
        window.toggleInformation()
        Swag.require(window.documentArea() == fullScreenArea)
    }
}

// The information stands beside the document while there is room, floats over it otherwise, and
// keeps the width the reader gave it.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/comprehensive.txt"), true, width: 960)
    let full   = window.documentPanel.position.width
    window.toggleInformation()
    window.applyLayout()
    let docked = window.documentPanel.position.width
    Swag.require(window.informationDocked() and docked < full - window.themeMetrics().infoSheet_Width)

    host.keyPress(.Escape)
    Swag.require(window.informationDocked())

    window.mainSplitter.setPaneSize(ViewerWindow.RightPanelIndex, 380)
    window.applyLayout()
    window.toggleInformation()
    window.applyLayout()
    Swag.require(not window.informationOpen() and window.documentPanel.position.width == full)
    window.toggleInformation()
    window.applyLayout()
    Swag.require(window.informationWidth == 380 and window.infoSheet.position.width == 380)

    window.setFullScreen(true)
    Swag.require(window.informationOpen() and not window.informationDocked())
    Swag.require(window.documentPanel.position.width == window.clientRect().width)
    host.keyPress(.Escape)
    Swag.require(not window.informationOpen())
}

// The right lane holds one panel: the analysis of the bytes and the information replace each other.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("bin/hex-telemetry.bin"), true, width: 960)
    for choice, index in window.choices where choice.key == "hex"
    {
        window.selectViewer(cast(u32, index))
        completeQueuedViewerFile(ref host, window)
        break
    }

    let button = unwrap window.currentSidePanelButton
    window.toggleInformation()
    Swag.require(window.informationDocked() and not button.isChecked)

    button.setChecked(true)
    button.sigCheckedChanged.call(button)
    Swag.require(not window.informationOpen() and window.currentSidePanelHost!.isVisible())

    window.toggleInformation()
    Swag.require(window.informationDocked() and not button.isChecked)
    Swag.require(not window.currentSidePanelHost!.isLocallyVisible())
}

// Archive members use the same corresponding viewer before and after foreground extraction.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    window.openExplorer(Path.combine(testSourceRoot(#curlocation), "fixtures", "zip/archive.zip"))
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.navigate(explorer.listing.path, "docs/")
    completeExplorer(ref host, explorer)
    explorer.selected = 0
    window.toggleInformation()
    completeInformation(ref host, window)
    Swag.require(window.information.viewer != null,
                 Format.toString("Archive information: extracted=%, exists=%, attempted=%, failure=%, preview=%",
                                 window.information.extracted,
                                 File.exists(window.information.extracted),
                                 window.information.extractionAttempted,
                                 window.information.extractionFailure,
                                 window.information.preview.error))
    window.information.describe(window.infoSheet)
    let selected = informationPages(window)
    let sheet    = selected[0].toString()
    Swag.require(Utf8.contains(sheet, Viewers.Archive.texts().ui_SourceRange))
    Swag.require(Utf8.contains(sheet, "[45, 86)"))
    Swag.require(Utf8.contains(sheet, "3578 AED7"))
    explorer.activate(0)
    Threading.waitUntil("the chosen member to open", func|host = ref host, window|()->bool
    {
        Swag.drainWork()
        host.pump()
        return not window.currentFile.isEmpty() or not window.pendingFile.isEmpty()
    })

    Swag.require(not window.currentFile.isEmpty() or not window.pendingFile.isEmpty())
    completeQueuedViewerFile(ref host, window)
    completeInformation(ref host, window)
    let opened = informationPages(window)
    Swag.require(selected.count == opened.count)
    for page in selected.count
    {
        Swag.require(selected[page] == opened[page], Format.toString("Explorer:\n%\nViewer:\n%", selected[page], opened[page]))
    }
}

// Music opened directly retains the online album and the recording's own tag identity.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = true
    let file     = scopeTestFixturePath("mp3/sample.mp3")
    let settings = ThumbnailSettings.capture(window)
    let key      = expect ThumbnailCache.key(file, settings: ThumbnailSettings.cacheIdentity(settings, file))
    let previous = ThumbnailCache.read(key)
    defer
    {
        if previous.isValid()
        {
            expect ThumbnailCache.write(key, ref previous)
        }
        else
        {
            discard catch File.delete(key)
        }
    }

    var artwork = Image.create(32, 32, .RGB8)
    let music   = OnlineMusic{title: "Discovery", firstReleaseDate: "2001-03-12"}
    let tags    = SoundTags{title: "One More Time", artist: "Daft Punk", albumArtist: "Album Artist"}
    music.label(ref artwork, ref tags)
    expect ThumbnailCache.write(key, ref artwork)
    window.openFile(file, remember: false)
    completeQueuedViewerFile(ref host, window)
    window.toggleInformation()
    completeInformation(ref host, window)
    Swag.require(window.explorer == null and window.infoSheet.title == "One More Time")
    let media = window.infoSheet.text()
    Swag.require(Utf8.contains(media, "Discovery") and Utf8.contains(media, "Daft Punk"), media)
    Swag.require(Utf8.contains(media, "Album Artist") and Utf8.contains(media, "MusicBrainz"))
    window.infoSheet.selectPage(1)
    Swag.require(Utf8.contains(window.infoSheet.text(), "Sample rate"))
}

// File identity and decoded readings stay fresh even when Explorer still holds an older listing.
#test
{
    let folder = Testing.tempFilePath("scope-information-refresh-", "")
    expect Directory.create(folder)
    let file = Path.combine(folder, "notes.txt")
    defer discard catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllText(file, "Before")
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.selected = 0
    window.toggleInformation()
    completeInformation(ref host, window)
    let listedSize = explorer.entries[0].size
    discard expect File.writeAllText(file, "After\nTwo lines\n")
    window.refreshInformation()
    completeInformation(ref host, window)
    Swag.require(explorer.entries[0].size == listedSize)
    Swag.require(window.information.entry.size == (expect File.info(file)).size)
    Swag.require(Utf8.contains(window.infoSheet.text(), "2 lines"))
}

private var g_ProbeDescriptions: u32
private var g_ProbeServices:     Viewer.HostServices

// A viewer that only counts how often the host has it describe the information sheet.
private func createProbeViewer(host: Viewer.Host)
{
    host.attachView(Wnd.create!{Wnd}(host.contentParent()))
    host.setDetails("Probe")
    host.setInformation(func||(_) { g_ProbeDescriptions += 1 })
    g_ProbeServices = host.services()
}

// A summary repeated as it stands leaves an open sheet alone. A new summary, or a viewer saying
// its contribution changed, has the sheet described again.
#test
{
    var registry = createViewerPluginRegistry()
    with var plugin: Viewer.Plugin
    {
        .key          = "probe"
        .staticName   = "Probe"
        .iconAtlas    = viewerIcons()
        .create       = ref createProbeViewer
        .smokeFixture = "probe/sample.probe"
        .addSelectors(".probe")
    }

    expect registry.register(#move plugin)
    let file = Testing.tempFilePath("scope-information-probe-", ".probe")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, "probe")
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, #move registry)
    window.openFile(file, remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == "probe")
    window.toggleInformation()
    Swag.require(window.infoSheet.isLocallyVisible() and g_ProbeDescriptions != 0)

    let view   = unwrap window.instances[window.activeChoiceIndex].view
    let opened = g_ProbeDescriptions
    g_ProbeServices.showDetails(view, "Probe")
    Swag.require(g_ProbeDescriptions == opened)
    g_ProbeServices.informationChanged(view)
    Swag.require(g_ProbeDescriptions > opened)
    let marked = g_ProbeDescriptions
    g_ProbeServices.showDetails(view, "Probe 2")
    Swag.require(g_ProbeDescriptions > marked)
}
