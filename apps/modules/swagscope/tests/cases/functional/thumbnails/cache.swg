#global #[Swag.StrictSafety]
#global private

using Core, Pixel, Gui

// Cleanup removes only old cache-shaped files and leaves unrelated files alone.
#test
{
    let root = Testing.tempFilePath("scope-cache-prune-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let cached = Path.combine(root, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA.png")
    let link   = Path.combine(root, "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB.ref")
    let other  = Path.combine(root, "unrelated.png")
    discard expect File.writeAllText(cached, "cache")
    discard expect File.writeAllText(link, "reference")
    discard expect File.writeAllText(other, "keep")
    let now = Time.Timestamp.utcNow().ticks
    expect ThumbnailCache.prune(root, now)
    Swag.require(File.exists(cached) and File.exists(link) and File.exists(other))
    expect ThumbnailCache.prune(root, now + 121 * Time.TicksPerDay)
    Swag.require(not File.exists(cached) and not File.exists(link) and File.exists(other))
}

// Clearing removes Scope's cache entries without touching neighbouring application data.
#test
{
    let root = Testing.tempFilePath("scope-cache-clear-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let cached = Path.combine(root, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA.png")
    let link   = Path.combine(root, "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB.ref")
    let other  = Path.combine(root, "unrelated.png")
    discard expect File.writeAllText(cached, "cache")
    discard expect File.writeAllText(link, "reference")
    discard expect File.writeAllText(other, "keep")
    Swag.require((expect ThumbnailCache.clear(root)) == 1)
    Swag.require(not File.exists(cached) and not File.exists(link) and File.exists(other))
    Swag.require((expect ThumbnailCache.clear(root)) == 0)
}

// Cache identity follows the source and the renderer version, not the executable that reads it,
// and separates archive members.
#test
{
    let source = Testing.tempFilePath("scope-thumbnail-source-", ".bin")
    defer catch File.delete(source)
    discard expect File.writeAllText(source, "one")
    let key = expect ThumbnailCache.key(source)
    defer catch File.delete(key)
    Swag.require(key == (expect ThumbnailCache.key(source)))
    Swag.require(key == (expect ThumbnailCache.key(source, renderer: ThumbnailCache.rendererIdentity())))
    Swag.require(key != (expect ThumbnailCache.key(source, "member")))
    Swag.require(key != (expect ThumbnailCache.key(source, renderer: "another renderer")))

    let display = expect ViewerDisplayCache.key(source, "image", ".svg", "display-2048", "scanfill-v2")
    Swag.require(display == (expect ViewerDisplayCache.key(source, "image", ".svg", "display-2048", "scanfill-v2")))
    Swag.require(display != (expect ViewerDisplayCache.key(source, "pdf", ".svg", "display-2048", "scanfill-v2")))
    Swag.require(display != (expect ViewerDisplayCache.key(source, "image", ".pdf", "display-2048", "scanfill-v2")))
    Swag.require(display != (expect ViewerDisplayCache.key(source, "image", ".svg", "display-4096", "scanfill-v2")))

    var image = Image.create(32, 24, .RGB8)
    image.fill(Color.fromRgb(255, 0, 0))
    expect ThumbnailCache.write(key, ref image)
    let cached = ThumbnailCache.read(key)
    Swag.require(cached.width == 32 and
                 cached.height == 24 and
                 cached.pixelColor(0, 0) == Color.fromRgb(255, 0, 0))
    discard expect File.writeAllText(key, "damaged cache")
    Swag.require(not ThumbnailCache.read(key).isValid())
    expect ThumbnailCache.write(key, ref image)
    Swag.require(ThumbnailCache.read(key).isValid())

    discard expect File.writeAllText(source, "changed source")
    let changed = expect ThumbnailCache.key(source)
    Swag.require(changed != key and not ThumbnailCache.read(changed).isValid())
}

// Online artwork settings reach only the keys of media that can take catalog artwork: a model, a
// picture or a document keeps its preview when they change.
#test
{
    var online: ThumbnailSettings
    online.onlineMovies       = true
    online.onlineMusic        = true
    online.movieDetection     = Viewers.Film.MovieDetectionSettings.defaults()
    online.movieLanguage      = "fr"
    online.movieProviderStamp = 7
    var offline = online
    offline.onlineMovies  = false
    offline.onlineMusic   = false
    offline.movieLanguage = "en"
    let first  = online.encode()
    let second = offline.encode()
    for name in ["scene.glb", "photo.png", "report.pdf"]
    {
        Swag.require(ThumbnailSettings.cacheIdentity(first, name) == ThumbnailSettings.cacheIdentity(second, name), name)
    }

    Swag.require(ThumbnailSettings.cacheIdentity(first, "Heat (1995).mkv") != ThumbnailSettings.cacheIdentity(second, "Heat (1995).mkv"))
    Swag.require(ThumbnailSettings.cacheIdentity(first, "track.flac") != ThumbnailSettings.cacheIdentity(second, "track.flac"))

    // A refresh still renews every preview.
    var renewed = online
    renewed.previewEpoch = 1
    Swag.require(ThumbnailSettings.cacheIdentity(first, "scene.glb") != ThumbnailSettings.cacheIdentity(renewed.encode(), "scene.glb"))
}

// The display cache uses fast compression without filtering. Both cache writers preserve their pixels.
#test
{
    let source = Testing.tempFilePath("scope-cache-png-level-", ".svg")
    defer discard catch File.delete(source)
    discard expect File.writeAllText(source, "<svg viewBox='0 0 96 64'/>")
    let thumbnail = expect ThumbnailCache.key(source)
    let display   = expect ViewerDisplayCache.key(source, "image", ".svg", "display-96×64", "scanfill-v2")
    defer discard catch File.delete(thumbnail)
    defer discard catch File.delete(display)

    var image = Image.create(96, 64, .RGBA8)
    for ref channel, index in image.pixels
    {
        let sample = index / 4 % 97
        deref channel = cast(u8, (sample * (index % 4 + 1) + index / 384 % 11 * 13) & 255)
    }

    expect ThumbnailCache.write(thumbnail, ref image, source)
    expect ViewerDisplayCache.write(display, ref image, source)
    let defaultPng = expect image.encodeToBytes("cache.png")
    let fastPng    = expect image.encodeToBytes("cache.png", Png.EncodeOptions{compressionLevel: .BestSpeed, filtering: false})
    let ordinary   = expect File.readAllBytes(thumbnail)
    let displayPng = expect File.readAllBytes(display)
    Swag.require(Slice.equals(ordinary.toSlice(), defaultPng.toSlice()))
    Swag.require(Slice.equals(displayPng.toSlice(), fastPng.toSlice()))

    let reopenedThumbnail = ThumbnailCache.read(thumbnail)
    let reopenedDisplay   = ViewerDisplayCache.read(display)
    for cached in [ref reopenedThumbnail, ref reopenedDisplay]
    {
        Swag.require(cached.width == image.width and cached.height == image.height)
        for y in image.height
        {
            for x in image.width
            {
                Swag.require(cached.pixelColor(x, y) == image.pixelColor(x, y))
            }
        }
    }
}

// A dated release goes straight to online artwork, even when no local codec can decode it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(64, 64)
    let source = Testing.tempFilePath("scope-no-codec-", " (1982).mkv")
    discard expect File.writeAllText(source, "not a decodable film")
    defer catch File.delete(source)
    let policy = ThumbnailSettings{onlineMovies: true, movieDetection: {minimumMinutes: 0}}
    var preview: ExplorerPreview
    preview.path     = source
    preview.settings = policy.encode()
    preview.start(ref host.surfaceWnd)
    preview.wait()
    host.pump()
    Swag.require(not preview.image.isValid() and not preview.service.ready)
    Swag.require(preview.needsOnline)
}

// A poster or a cover is a picture, whatever reader the file it illustrates uses.
#test
{
    var image = Image.create(24, 36, .RGB8)
    image.fill(Color.fromRgb(0, 0, 255))
    let bytes = expect Png.encodeToBytes(image)
    for readerKey in ["video", "sound"]
    {
        var preview: ExplorerPreview
        preview.readerKey = readerKey
        let drawn = expect preview.renderOnlineImage(bytes.toSlice())
        Swag.require(drawn.width == 24 and drawn.height == 36)
    }
}

// A cached preview survives a fresh operation without initializing its renderer.
#test
{
    var host: Testing.HeadlessHost
    host.setup(64, 64)
    let source = Testing.tempFilePath("scope-thumbnail-cached-", ".txt")
    defer catch File.delete(source)
    discard expect File.writeAllText(source, "cached document")
    let key = expect ThumbnailCache.key(source)
    defer catch File.delete(key)
    var image = Image.create(24, 18, .RGB8)
    image.fill(Color.fromRgb(0, 0, 255))
    expect ThumbnailCache.write(key, ref image)
    for _ in 2
    {
        var preview: ExplorerPreview
        preview.path = source
        preview.start(ref host.surfaceWnd)
        preview.wait()
        host.pump()
        Swag.require(preview.image.isValid() and preview.error.isEmpty())
        Swag.require(not preview.service.ready)
    }
}

// A file no renderer can draw is remembered, so its next visit does not parse it again.
#test
{
    var host: Testing.HeadlessHost
    host.setup(64, 64)
    let source = Testing.tempFilePath("scope-broken-", ".glb")
    discard expect File.writeAllText(source, "not a scene")
    defer catch File.delete(source)
    let settings = ThumbnailSettings.cacheIdentity("", source)
    let key      = expect ThumbnailCache.key(source, settings: settings)
    defer catch File.delete(key)

    var first: ExplorerPreview
    first.path = source
    first.start(ref host.surfaceWnd)
    first.wait()
    host.pump()
    Swag.require(not first.image.isValid() and first.service.ready)
    let remembered = ThumbnailCache.read(key)
    Swag.require(first.failure == .Error and cachedThumbnailFailure(ref remembered) == .Error)

    var second: ExplorerPreview
    second.path = source
    second.start(ref host.surfaceWnd)
    second.wait()
    host.pump()
    Swag.require(not second.image.isValid() and not second.service.ready and second.failure == .Error)

    // Once the file changes, it is tried again.
    discard expect File.writeAllText(source, "still not a scene, but another one")
    var third: ExplorerPreview
    third.path = source
    third.start(ref host.surfaceWnd)
    third.wait()
    host.pump()
    Swag.require(third.service.ready)
    catch File.delete(expect ThumbnailCache.key(source, settings: settings))
}

// A cached frame stays a worker fallback while final artwork is due. Once a provider result
// is stamped, including a miss, revisiting the folder has no network work to schedule.
#test
{
    var host: Testing.HeadlessHost
    host.setup(64, 64)
    let source = Testing.tempFilePath("scope-staged-", " (1982).mkv")
    discard expect File.writeAllText(source, "fixture")
    defer catch File.delete(source)
    let policy   = ThumbnailSettings{onlineMovies: true, movieDetection: {minimumMinutes: 0}}
    let settings = policy.encode()
    let key      = expect ThumbnailCache.key(source, settings: ThumbnailSettings.cacheIdentity(settings, source))
    defer catch File.delete(key)
    var frame = Image.create(24, 18, .RGB8)
    expect ThumbnailCache.write(key, ref frame)

    var preview: ExplorerPreview
    preview.path     = source
    preview.settings = settings
    preview.start(ref host.surfaceWnd)
    preview.wait()
    host.pump()
    Swag.require(preview.image.isValid() and preview.needsOnline)
    Swag.require(not preview.service.ready)

    stampMovieCache(ref frame)
    expect ThumbnailCache.write(key, ref frame)
    var visited: ExplorerPreview
    visited.path     = source
    visited.settings = settings
    visited.start(ref host.surfaceWnd)
    visited.wait()
    host.pump()
    Swag.require(visited.image.isValid() and not visited.needsOnline)
}

// Home asks for local artwork only. It keeps the poster that the Explorer found, in place of a
// frame, and remembers it for its next opening. It shows a frame when online films are off, or when
// the folder of the film is set to local pictures.
#test
{
    var host: Testing.HeadlessHost
    host.setup(64, 64)
    let source = Testing.tempFilePath("scope-home-", " (1982).mkv")
    discard expect File.writeAllText(source, "fixture")
    defer catch File.delete(source)
    var policy = ThumbnailSettings{onlineMovies: true, movieDetection: {minimumMinutes: 0}}
    let online = expect ThumbnailCache.key(source, settings: ThumbnailSettings.cacheIdentity(policy.encode(), source))
    defer catch File.delete(online)
    policy.localArtworkOnly = true
    let local = expect ThumbnailCache.key(source, settings: ThumbnailSettings.cacheIdentity(policy.encode(), source))
    defer catch File.delete(local)
    Swag.require(local != online)

    var frame = Image.create(24, 18, .RGB8)
    expect ThumbnailCache.write(local, ref frame)
    expect ThumbnailCache.rememberFile(source, local)
    var poster = Image.create(20, 30, .RGB8)
    stampMovieCache(ref poster)
    expect ThumbnailCache.write(online, ref poster)

    var home: ExplorerPreview
    home.path        = source
    home.recentFile  = true
    home.foundPoster = true
    home.settings    = policy.encode()
    home.start(ref host.surfaceWnd)
    home.wait()
    host.pump()
    Swag.require(home.image.height == 30 and not home.needsOnline and not home.service.ready)
    Swag.require(ThumbnailCache.readRecentFile(source).height == 30)

    // The picture remembered from the last session follows the settings too.
    for allowed in [true, false]
    {
        var saved: ExplorerPreview
        saved.path        = source
        saved.recentFile  = true
        saved.cachedOnly  = true
        saved.foundPoster = allowed
        saved.settings    = policy.encode()
        saved.start(ref host.surfaceWnd)
        saved.wait()
        host.pump()
        Swag.require(saved.image.isValid() == allowed)
    }

    var folder: ExplorerPreview
    folder.path       = source
    folder.recentFile = true
    folder.settings   = policy.encode()
    folder.start(ref host.surfaceWnd)
    folder.wait()
    host.pump()
    Swag.require(folder.image.height == 18)

    policy.onlineMovies = false
    let plain = expect ThumbnailCache.key(source, settings: ThumbnailSettings.cacheIdentity(policy.encode(), source))
    defer catch File.delete(plain)
    expect ThumbnailCache.write(plain, ref frame)
    var offline: ExplorerPreview
    offline.path        = source
    offline.recentFile  = true
    offline.foundPoster = true
    offline.settings    = policy.encode()
    offline.start(ref host.surfaceWnd)
    offline.wait()
    host.pump()
    Swag.require(offline.image.height == 18)
}

#test
{
    let folder = Testing.tempFilePath("scope-album-", "")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    let song  = Path.combine(folder, "01.flac")
    let cover = Path.combine(folder, "cover.jpg")
    discard expect File.writeAllText(song, "fixture")
    Swag.require(localAlbumArtwork(song).isEmpty())
    discard expect File.writeAllText(cover, "artwork fixture")
    Swag.require(localAlbumArtwork(song) == cover)
    let key = expect ThumbnailCache.key(folder)
    defer catch File.delete(key)
    var placeholder = Image.create(1, 1, .RGBA8)
    expect ThumbnailCache.write(key, ref placeholder)
    Swag.require(ThumbnailCache.read(key).isValid())
}

// A later album folder is identified only when its tile enters the viewport.
#test
{
    var host: Testing.HeadlessHost
    host.setup(64, 64)
    let folder = Testing.tempFilePath("scope-lazy-album-", "")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    let song = Path.combine(folder, "01.flac")
    discard expect File.writeAllText(song, "fixture")
    let key = expect ThumbnailCache.key(folder)
    defer catch File.delete(key)
    var preview: ExplorerPreview
    preview.path = folder
    preview.start(ref host.surfaceWnd)
    preview.wait()
    host.pump()
    Swag.require(preview.mediaFile == song and preview.image.isValid() and preview.image.width == 1)
}
