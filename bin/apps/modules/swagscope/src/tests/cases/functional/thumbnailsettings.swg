#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel, Viewers

// Both configurable rules apply independently of the thumbnail's arrangement.
#test
{
    var settings = ThumbnailSettings{onlineMovies: true, movieDetection: Film.MovieDetectionSettings.defaults()}
    Swag.require(not onlinePreviewWanted("VID_20261115_102030.mp4", ref settings, 120))
    Swag.require(not onlinePreviewWanted("screen-recording.webm", ref settings, 300))
    Swag.require(not onlinePreviewWanted("tutorial.mkv", ref settings, 900))
    Swag.require(onlinePreviewWanted("Blade.Runner.1982.1080p.mkv", ref settings, 7000))
    Swag.require(not onlinePreviewWanted("Blade.Runner.1982.mkv", ref settings, 600))
    Swag.require(not onlinePreviewWanted("Blade Runner.mkv", ref settings, 7000))
    Swag.require(not onlinePreviewWanted("cover.jpg", ref settings, 7000))
    settings.movieDetection.namePattern    = ""
    settings.movieDetection.minimumMinutes = 0
    Swag.require(onlinePreviewWanted("Short film.mkv", ref settings, 600))
    settings.localArtworkOnly = true
    Swag.require(not onlinePreviewWanted("Short film.mkv", ref settings, 600))
}

#test
{
    let previous = Film.g_MovieDetectionSettings
    defer Film.g_MovieDetectionSettings = previous
    var host: Testing.HeadlessHost
    host.setup(880, 560)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer                              = explorer
    window.onlineMovies                          = true
    Film.g_MovieDetectionSettings.namePattern    = #raw "^Movie_"
    Film.g_MovieDetectionSettings.minimumMinutes = 12
    let original = ThumbnailSettings.capture(window)
    Swag.require(Serialization.TagBin.hasSignature(cast([..] const u8, original)))
    let restored = expect ThumbnailSettings.decode(original)
    Swag.require(restored.onlineMovies)
    Swag.require(restored.movieDetection.namePattern == #raw "^Movie_")
    Swag.require(restored.movieDetection.minimumMinutes == 12)
    for board in [ExplorerBoard.Grid, .Posters, .Covers]
    {
        explorer.forced      = true
        explorer.forcedBoard = board
        Swag.require(ThumbnailSettings.capture(window) == original)
    }

    let saved = saveViewerState(window)
    Film.g_MovieDetectionSettings = {}
    loadViewerState(window, cast([..] const u8, saved))
    Swag.require(Film.g_MovieDetectionSettings.namePattern == #raw "^Movie_")
    Swag.require(Film.g_MovieDetectionSettings.minimumMinutes == 12)
    Film.g_MovieDetectionSettings.namePattern = "["
    var error: Swag.Error
    catch Film.g_MovieDetectionSettings.validate() into error
    Swag.require(error.value() != null)
}

// Refresh retries unchanged files instead of reusing a failed or stale preview identity.
#test
{
    var host: Testing.HeadlessHost
    host.setup(880, 560)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    explorer.setMode(.Names)
    let source = Path.combine(testSourceRoot(#curlocation), "fixtures", "txt/comprehensive.txt")
    explorer.navigate(unwrap Path.directoryName(source))
    completeExplorer(ref host, explorer)
    explorer.refreshPreviewSettings()
    let original = expect ThumbnailCache.key(source, settings: ThumbnailSettings.cacheIdentity(explorer.previewSettings, source))
    explorer.forceRefresh()
    completeExplorer(ref host, explorer)
    explorer.refreshPreviewSettings()
    let refreshed = expect ThumbnailCache.key(source, settings: ThumbnailSettings.cacheIdentity(explorer.previewSettings, source))
    Swag.require(refreshed != original)
    explorer.forceRefresh()
    completeExplorer(ref host, explorer)
    explorer.refreshPreviewSettings()
    Swag.require((expect ThumbnailCache.key(source, settings: ThumbnailSettings.cacheIdentity(explorer.previewSettings, source))) != refreshed)
}

// Appearance and temporary file-viewer choices leave default previews intact.
#test
{
    let previousMarkdown = MarkdownText.g_ViewerSettings
    defer MarkdownText.g_ViewerSettings = previousMarkdown
    var host: Testing.HeadlessHost
    host.setup(880, 560)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    explorer.setMode(.Names)
    let source = Path.combine(testSourceRoot(#curlocation), "fixtures", "md/comprehensive.md")
    MarkdownText.g_ViewerSettings = {themeIndex: 1, widthIndex: 2, zoomPercent: 125}
    explorer.refreshPreviewSettings()
    let originalSettings = String.from(explorer.previewSettings)
    let originalKey      = expect ThumbnailCache.key(source, settings: ThumbnailSettings.cacheIdentity(originalSettings, source))
    var image            = Image.create(8, 8, .RGB8)
    explorer.entries.add({name: "md/comprehensive.md", path: source, attempted: true,
                          texture: host.app.renderer.addImage(ref image)})
    explorer.cached.add(0)
    let generation = explorer.generation
    MarkdownText.g_ViewerSettings.themeIndex = 5
    explorer.refreshPreviewSettings()
    Swag.require(explorer.generation == generation and explorer.cached.count == 1)
    Swag.require(explorer.entries[0].attempted and explorer.entries[0].texture.isValid())
    Swag.require(explorer.previewSettings == originalSettings)
    Swag.require(originalKey == (expect ThumbnailCache.key(source, settings: ThumbnailSettings.cacheIdentity(explorer.previewSettings, source))))
    Swag.require(ThumbnailSettings.capture(window) == explorer.previewSettings)

    window.setFileViewer(source, "markdown", "text")
    explorer.refreshPreviewSettings()
    Swag.require(explorer.generation == generation and explorer.cached.count == 1)
    Swag.require(explorer.entries[0].attempted and explorer.entries[0].texture.isValid())
    Swag.require(originalKey == (expect ThumbnailCache.key(source, settings: ThumbnailSettings.cacheIdentity(explorer.previewSettings, source))))
}

// Both user corrections survive the same application-state save and restore as the real window.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-choices-%.scc", Guid64.random()))
    defer catch File.delete(path)
    host.app.setStatePath(path)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let album  = ExplorerEntry{path: scopeTestFixturePath("wav/pacman-beginning.wav"), size: 20, creationStamp: 3, modifiedStamp: 4}
    let id     = "48140466-cff6-3222-bd55-63c27e43190d"
    window.privacy.rememberMusicChoice(ref album, id, album.path)
    expect host.app.saveState()
    window.musicChoices.clear()
    expect host.app.loadState()
    Swag.require(musicChoiceId(window.musicChoices.toSlice(), ref album) == id)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let window  = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let first   = ExplorerEntry{path: "C:/films/first.mkv", size: 10, creationStamp: 1, modifiedStamp: 2}
    let second  = ExplorerEntry{path: "C:/films/second.mkv", size: 20, creationStamp: 3, modifiedStamp: 4}
    let musicId = "48140466-cff6-3222-bd55-63c27e43190d"
    setMusicChoice(ref window.musicChoices, ref second, musicId)
    let musicSettings = expect ThumbnailSettings.decode(ThumbnailSettings.capture(window, ref second))
    Swag.require(musicSettings.musicId == musicId)
    Swag.require((expect ThumbnailSettings.decode(ThumbnailSettings.capture(window, ref first))).musicId.isEmpty())

    var file: File.FileInfo
    file.size = 10
    var selected = ThumbnailSettings{choiceSize: file.size, choiceCreationStamp: Hash.hash64(file.creationTime),
                                     choiceModifiedStamp: Hash.hash64(file.lastWriteTime)}
    Swag.require(selected.choiceMatches(ref file))
    file.size += 1
    Swag.require(not selected.choiceMatches(ref file))
}
