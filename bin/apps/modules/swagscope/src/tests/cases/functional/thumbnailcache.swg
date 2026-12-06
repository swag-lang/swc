#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui

// Cleanup removes only old cache-shaped files and leaves unrelated files alone.
#test
{
    let root = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-cache-prune-%", Guid64.random()))
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let cached = Path.combine(root, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA.png")
    let other  = Path.combine(root, "unrelated.png")
    discard expect File.writeAllText(cached, "cache")
    discard expect File.writeAllText(other, "keep")
    let now = Time.Timestamp.utcNow().ticks
    expect ThumbnailCache.prune(root, now)
    Swag.require(File.exists(cached) and File.exists(other))
    expect ThumbnailCache.prune(root, now + 121 * Time.TicksPerDay)
    Swag.require(not File.exists(cached) and File.exists(other))
}

// Clearing removes Scope's cache entries without touching neighbouring application data.
#test
{
    let root = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-cache-clear-%", Guid64.random()))
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let cached = Path.combine(root, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA.png")
    let other  = Path.combine(root, "unrelated.png")
    discard expect File.writeAllText(cached, "cache")
    discard expect File.writeAllText(other, "keep")
    Swag.require((expect ThumbnailCache.clear(root)) == 1)
    Swag.require(not File.exists(cached) and File.exists(other))
    Swag.require((expect ThumbnailCache.clear(root)) == 0)
}

// Cache identity follows both the source and application, and separates archive members.
#test
{
    let source = Path.combine(Env.getSpecialDirectory(.Temp), "thumbnail-source.bin")
    let app    = Path.combine(Env.getSpecialDirectory(.Temp), "thumbnail-app.bin")
    defer catch File.delete(source)
    defer catch File.delete(app)
    discard expect File.writeAllText(source, "one")
    discard expect File.writeAllText(app, "app")
    let key = expect ThumbnailCache.key(source, executable: app)
    defer catch File.delete(key)
    Swag.require(key == (expect ThumbnailCache.key(source, executable: app)))
    Swag.require(key != (expect ThumbnailCache.key(source, "member", app)))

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
    let changed = expect ThumbnailCache.key(source, executable: app)
    Swag.require(changed != key and not ThumbnailCache.read(changed).isValid())
    discard expect File.writeAllText(app, "changed application")
    Swag.require(changed != (expect ThumbnailCache.key(source, executable: app)))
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
    let source = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-no-codec-% (1982).mkv", Guid64.random()))
    discard expect File.writeAllText(source, "not a decodable film")
    defer catch File.delete(source)
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref buffer, ThumbnailSettings{onlineMovies: true, movieDetection: {minimumMinutes: 0}})
    var preview: ExplorerPreview
    preview.path     = source
    preview.settings = buffer.toString()
    preview.start(ref host.surfaceWnd)
    preview.wait()
    host.pump()
    Swag.require(not preview.image.isValid() and not preview.service.ready)
    Swag.require(preview.needsOnline)
}

// A cached preview survives a fresh operation without initializing its renderer.
#test
{
    var host: Testing.HeadlessHost
    host.setup(64, 64)
    let source = Path.combine(Env.getSpecialDirectory(.Temp), "thumbnail-cached.txt")
    discard expect File.writeAllText(source, "cached document")
    defer catch File.delete(source)
    let key = expect ThumbnailCache.key(source)
    defer catch File.delete(key)
    var image = Image.create(24, 18, .RGB8)
    image.fill(Color.fromRgb(0, 0, 255))
    expect ThumbnailCache.write(key, ref image)
    for 2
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

// A cached frame stays a worker fallback while final artwork is due. Once a provider result
// is stamped, including a miss, revisiting the folder has no network work to schedule.
#test
{
    var host: Testing.HeadlessHost
    host.setup(64, 64)
    let source = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-staged-% (1982).mkv", Guid64.random()))
    discard expect File.writeAllText(source, "fixture")
    defer catch File.delete(source)
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref buffer, ThumbnailSettings{onlineMovies: true, movieDetection: {minimumMinutes: 0}})
    let settings = buffer.toString()
    let key      = expect ThumbnailCache.key(source, settings: settings)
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

#test
{
    let folder = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-album-%", Guid64.random()))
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
    let folder = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-lazy-album-%", Guid64.random()))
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
