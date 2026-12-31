#global #[Swag.StrictSafety]
#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

// Native previews and timed media render using the packaged resources.
#test
{
    Swag.require(not FontFamily.hasSystemFontAccess())
    var service: ThumbnailService
    let video = expect service.render(scopeTestFixturePath("mp4/glint-aac-mjpeg.mp4"))
    Swag.require(video.isValid())
    let image = expect service.render(scopeTestFixturePath("svg/sample.svg"))
    Swag.require(image.isValid())
    let text = expect service.render(scopeTestFixturePath("txt/comprehensive.txt"))
    Swag.require(text.isValid())
}

// One background renderer handles subtitle content and can reuse its state for a video frame.
#test
{
    let file = Testing.tempFilePath("scope-subtitle-preview-", ".vtt")
    defer catch File.delete(file)
    discard expect File.writeAllText(file, "WEBVTT\n\n00:00.000 --> 00:01.000\nVisible subtitle words\n")
    var service: ThumbnailService
    let subtitle = expect service.render(file)
    Swag.require(subtitle.width == 320 and subtitle.height == 240)
    let video = expect service.render(scopeTestFixturePath("mp4/glint-aac-mjpeg.mp4"))
    Swag.require(video.isValid())
}

// Reader-specific previews share the normal file-opening classification.
#test
{
    let registry = createViewerPluginRegistry()

    let markdown = expect renderThumbnail(ref registry, scopeTestFixturePath("md/markdown-images.md"))
    Swag.require(markdown.isValid() and markdown.height == 320 and markdown.width < markdown.height)

    let htmlPath = scopeTestFixturePath("html/sample.html")
    let html     = expect renderThumbnail(ref registry, htmlPath)
    Swag.require(html.isValid())

    let rtfPath = scopeTestFixturePath("rtf/sample.rtf")
    let rtf     = expect renderThumbnail(ref registry, rtfPath)
    Swag.require(rtf.isValid())

    let pdf = expect renderThumbnail(ref registry, scopeTestFixturePath("pdf/sample.pdf"))
    Swag.require(pdf.isValid())

    let image = expect renderThumbnail(ref registry, scopeTestFixturePath("svg/sample.svg"))
    Swag.require(image.isValid())

    let video = expect renderThumbnail(ref registry, scopeTestFixturePath("mp4/glint-aac-mjpeg.mp4"))
    Swag.require(video.isValid())

    let comic = expect renderThumbnail(ref registry, scopeTestFixturePath("cbz/sample.cbz"))
    Swag.require(comic.isValid())
    let archive = expect renderThumbnail(ref registry, scopeTestFixturePath("7z/field-kit.7z"))
    Swag.require(archive.isValid())
    let tracePath = scopeTestFixturePath("trace/render.json")
    Swag.require(registry.previewReader(tracePath, tracePath, "") == "trace")
    let trace = expect renderThumbnail(ref registry, tracePath)
    Swag.require(trace.width == 320 and trace.height == 240)
    let sound = expect renderThumbnail(ref registry, scopeTestFixturePath("wav/pacman-beginning.wav"))
    Swag.require(sound.width == 320 and sound.height == 240)
    var colors: ThemeColors
    colors.setLight()
    Swag.require(sound.pixelColor(0, 0) == colors.view_Bk)
}

// A damaged document does not use its source bytes as a substitute for the reader.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-rtf-thumbnail-", ".rtf")
    defer catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "not an RTF document")

    var service: ThumbnailService
    let image = expect service.render(fileName)
    Swag.require(not image.isValid())
}

// A malformed model follows the widget's decoder-error route to its file icon.
#test
{
    let fileName = Testing.tempFilePath("scope-broken-model-thumbnail-", ".glb")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, [0x67_u8, 0x6C_u8, 0x54_u8, 0x46_u8, 2_u8, 0_u8])

    var service: ThumbnailService
    var error:   Swag.Error
    let image = catch service.render(fileName) into error orelse {}
    Swag.require(error.value() != null and not image.isValid())
}

// Readers with previewable content yield a bounded image.
#test
{
    // The model callback is exercised by the Vulkan thumbnail integration test.
    let registry = createViewerPluginRegistry()
    var service: ThumbnailService
    var checked  = 0_u64
    for ref plugin in registry.plugins where plugin.key != "model" and plugin.smokeFixture.count
    {
        let file  = scopeTestFixturePath(plugin.smokeFixture)
        let image = expect service.render(file)
        if image.isValid()
        {
            Swag.require(Math.max(image.width, image.height) <= 320, plugin.key)
        }

        checked += 1
    }

    Swag.require(checked + 1 == registry.plugins.count)
}

// Large text documents contribute only the bounded source prefix to a thumbnail.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-thumbnail-bounded-", ".md")
    defer discard catch File.delete(fileName)

    var source: String
    for _ in 256
    {
        source += "A repeated paragraph keeps the thumbnail input much larger than its preview budget.\n"
    }

    discard expect File.writeAllText(fileName, source)

    let sample = expect Viewer.readTextPrefix(fileName, ThumbnailSourceSize)
    Swag.require(source.count > 16 * 1024 and sample.count == 16 * 1024)
    var service: ThumbnailService
    let image = expect service.render(fileName)
    Swag.require(image.isValid())

    // The tail must not affect the result. Compare the same file truncated to its budget;
    // a wall-clock deadline here would fail when unrelated work delays the process.
    discard expect File.writeAllText(fileName, sample)
    let bounded = expect service.render(fileName)
    Swag.require(image.width == bounded.width and image.height == bounded.height)
    Swag.require(Slice.equals(image.pixels.toSlice(), bounded.pixels.toSlice()))
}

// Authored backgrounds survive rasterization and the Explorer's preparation for display.
#test
{
    const Markup = """<html><body style="margin:0;background:#172b44"><div style="width:60px;height:60px;background:#d56735"></div></body></html>"""
    let file = Testing.tempFilePath("scope-authored-preview-", ".html")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, Markup)

    let plugin = Html.viewerPlugin()
    var image  = expect plugin.thumbnail!(file, 160)
    Swag.require(image.isValid() and image.height == 160 and image.width == 128)
    Swag.require(image.pixelColor(5, 5).argb == Color.fromRgb(213, 103, 53).argb)
    Swag.require(image.pixelColor(70, 10).argb == Color.fromRgb(23, 43, 68).argb)
}

// The Explorer keys only reader-rendered previews by palette.
#test
{
    var dark  = ThumbnailSettings{palette: .Encre}.encode()
    var light = ThumbnailSettings{palette: .Papier}.encode()
    let path  = scopeTestFixturePath("md/comprehensive.md")
    let photo = scopeTestFixturePath("svg/sample.svg")
    Swag.require(ThumbnailSettings.cacheIdentity(dark, path, themed: true) !=
                 ThumbnailSettings.cacheIdentity(light, path, themed: true))
    Swag.require(ThumbnailSettings.cacheIdentity(dark, photo) ==
                 ThumbnailSettings.cacheIdentity(light, photo))

    let registry = createViewerPluginRegistry()
    Swag.require(thumbnailUsesTheme(ref registry, path) and not thumbnailUsesTheme(ref registry, photo))
    let encre  = expect renderThumbnail(ref registry, path, palette: .Encre)
    let papier = expect renderThumbnail(ref registry, path, palette: .Papier)
    Swag.require(encre.isValid() and papier.isValid())
    Swag.require(encre.pixelColor(0, 0).relativeLuminance() < papier.pixelColor(0, 0).relativeLuminance())
}

// A renamed file and a selected alternate reader go through the same classification as opening.
#test
{
    let source = scopeTestFixturePath("png/title.png")
    let path   = Testing.tempFilePath("scope-reader-preview-", ".unknown")
    defer discard catch File.delete(path)
    let bytes = expect File.readAllBytes(source)
    discard expect File.writeAllBytes(path, bytes.toSlice())

    let registry = createViewerPluginRegistry()
    let offered  = registry.choices(path)
    Swag.require(not offered.isEmpty() and offered[0].key == "image")
    Swag.require(registry.previewReader(path, path, "") == "image")
    Swag.require(registry.previewReader(path, path, "hex") == "hex")

    var service: ThumbnailService
    service.palette = .Encre
    let image = expect service.render(path)
    let hex   = expect service.render(path, "hex")
    Swag.require(image.isValid() and
                 hex.isValid() and
                 not Slice.equals(image.pixels.toSlice(), hex.pixels.toSlice()))
}
