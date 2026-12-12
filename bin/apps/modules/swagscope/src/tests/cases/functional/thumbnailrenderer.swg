#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

private func thumbnailFixture(name: string)->String => scopeTestFixturePath(name, #curlocation)

// Image and video decoders do not initialize the text-card canvas, and the text card draws
// in the embedded interface face: a test run has no installed font to offer it.
#test
{
    Swag.require(not FontFamily.hasSystemFontAccess())
    var service: ThumbnailService
    let video = expect service.render(thumbnailFixture("mp4/glint-aac-mjpeg.mp4"))
    Swag.require(video.isValid() and service.renderer.bodyFont == null)
    let image = expect service.render(thumbnailFixture("svg/sample.svg"))
    Swag.require(image.isValid() and service.renderer.bodyFont == null)
    let text = expect service.render(thumbnailFixture("txt/comprehensive.txt"))
    Swag.require(text.isValid() and service.renderer.bodyFont != null)
}

// One background renderer handles subtitle content and can reuse its state for a video frame.
#test
{
    let file = Testing.tempFilePath("scope-subtitle-preview-", ".vtt")
    defer catch File.delete(file)
    discard expect File.writeAllText(file, "WEBVTT\n\n00:00.000 --> 00:01.000\nVisible subtitle words\n")
    var service: ThumbnailService
    let subtitle = expect service.render(file)
    Swag.require(subtitle.width == 256 and subtitle.height == 320)
    let video = expect service.render(thumbnailFixture("mp4/glint-aac-mjpeg.mp4"))
    Swag.require(video.isValid())
}

// Both source paths render without creating a GUI application or a viewer window.
#test
{
    var renderer = expect ThumbnailRenderer.create()
    let markdown = expect renderer.render(thumbnailFixture("md/markdown-images.md"), "Markdown", true)
    Swag.require(markdown.width == 256 and markdown.height == 320)
    Swag.require(markdown.pixelColor(0, 0).argb == Color.fromRgb(238, 239, 240).argb)
    Swag.require(markdown.pixelColor(245, 310).argb == Color.fromRgb(255, 255, 255).argb)

    let binary = expect renderer.render(thumbnailFixture("pdf/sample.pdf"), "PDF", false)
    Swag.require(binary.width == 256 and binary.height == 320)
    Swag.require(binary.pixelColor(18, 50).argb == Color.fromRgb(255, 255, 255).argb)

    let repeated = expect renderer.render(thumbnailFixture("md/markdown-images.md"), "Markdown", true)
    Swag.require(repeated.width == markdown.width and repeated.height == markdown.height)
    Swag.require(repeated.pixelColor(0, 0).argb == markdown.pixelColor(0, 0).argb)
}

// Plugin decoders and the shared source renderer both bypass viewer construction.
#test
{
    var renderer = expect ThumbnailRenderer.create()
    let registry = createViewerPluginRegistry()

    let markdown = expect renderThumbnail(ref registry, ref renderer, thumbnailFixture("md/markdown-images.md"))
    Swag.require(markdown.width == 256 and markdown.height == 320)

    let htmlPath   = thumbnailFixture("html/sample.html")
    let html       = expect renderThumbnail(ref registry, ref renderer, htmlPath)
    let htmlSource = expect renderer.render(htmlPath, "HTML", true)
    Swag.require(html.isValid() and not Slice.equals(html.pixels.toSlice(), htmlSource.pixels.toSlice()))

    let rtfPath   = thumbnailFixture("rtf/sample.rtf")
    let rtf       = expect renderThumbnail(ref registry, ref renderer, rtfPath)
    let rtfSource = expect renderer.render(rtfPath, "RTF", true)
    Swag.require(rtf.isValid() and not Slice.equals(rtf.pixels.toSlice(), rtfSource.pixels.toSlice()))

    let pdf = expect renderThumbnail(ref registry, ref renderer, thumbnailFixture("pdf/sample.pdf"))
    Swag.require(pdf.isValid())
    let genericPdf = expect renderer.render(thumbnailFixture("pdf/sample.pdf"), "PDF", false)
    Swag.require(not Slice.equals(pdf.pixels.toSlice(), genericPdf.pixels.toSlice()))

    let image = expect renderThumbnail(ref registry, ref renderer, thumbnailFixture("svg/sample.svg"))
    Swag.require(image.isValid())

    let video = expect renderThumbnail(ref registry, ref renderer, thumbnailFixture("mp4/glint-aac-mjpeg.mp4"))
    Swag.require(video.isValid())

    let comic = expect renderThumbnail(ref registry, ref renderer, thumbnailFixture("cbz/comic.cbz"))
    Swag.require(comic.isValid())
    let genericComic = expect renderer.render(thumbnailFixture("cbz/comic.cbz"), "Comic book", false)
    Swag.require(not Slice.equals(comic.pixels.toSlice(), genericComic.pixels.toSlice()))
    let sound = expect renderThumbnail(ref registry, ref renderer, thumbnailFixture("wav/pacman-beginning.wav"))
    Swag.require(sound.width == 256 and sound.height == 128)
    Swag.require(sound.pixelColor(0, 0).argb == Color.fromRgb(248, 249, 250).argb)
    var waveform = false
    for x in 16 to 240 where sound.pixelColor(x, 64).argb != Color.fromRgb(248, 249, 250).argb
    {
        waveform = true
    }

    Swag.require(waveform)
}

// A damaged document leaves the shared text card available when its decoder declines it.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-rtf-thumbnail-", ".rtf")
    defer catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "not an RTF document")

    var service: ThumbnailService
    let image = expect service.render(fileName)
    Swag.require(image.isValid() and image.width == 256 and image.height == 320)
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

// Readers that do not need a graphics device each yield a bounded image or neutral file card.
#test
{
    // The model callback is exercised by the Vulkan thumbnail integration test.
    let registry = createViewerPluginRegistry()
    var service: ThumbnailService
    var checked  = 0_u64
    for ref plugin in registry.plugins where plugin.key != "model" and plugin.smokeFixture.count
    {
        let file  = thumbnailFixture(plugin.smokeFixture)
        let image = expect service.render(file)
        Swag.require(image.isValid() and Math.max(image.width, image.height) <= 320)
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
    for 256
    {
        source += "A repeated paragraph keeps the thumbnail input much larger than its preview budget.\n"
    }

    discard expect File.writeAllText(fileName, source)

    var renderer = expect ThumbnailRenderer.create()
    let sample   = expect renderer.readText(fileName)
    Swag.require(source.count > 16 * 1024 and sample.count == 16 * 1024)
    let image = expect renderer.render(fileName, "Markdown", true)
    Swag.require(image.isValid())

    // The tail must not affect the result. Compare the same file truncated to its budget;
    // a wall-clock deadline here would fail when unrelated work delays the process.
    discard expect File.writeAllText(fileName, sample)
    let bounded = expect renderer.render(fileName, "Markdown", true)
    Swag.require(image.width == bounded.width and image.height == bounded.height)
    Swag.require(Slice.equals(image.pixels.toSlice(), bounded.pixels.toSlice()))
}
