#global private

using Core, Pixel, Gui, TrueType, Audio, Viewers

private struct Fixture
{
    name:    string
    viewer:  string
    aliasOf: string = ""
}

// A collection wraps a real face and still exposes its character map to the font reader.
#test
{
    let bytes = expect File.readAllBytes(scopeTestFixturePath("ttc/arabic.ttc"))
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()
    Swag.require(face.hasChar('ع'))
    let bold = expect Face.loadAt(bytes.toSlice(), 1)
    defer bold.destroy()
    Swag.require(bold.hasChar('ع'))
}

// Every canonical format fixture and named variant selects its intended reading surface.
#test
{
    const Cases: [?] Fixture = [
        Fixture{"txt/sample.txt", "text"},
        Fixture{"txt/field-notes.txt", "text"},
        Fixture{"cpp/code-example.cpp", "code"},
        Fixture{"cpp/field-station.cpp", "code"},
        Fixture{"md/sample.md", "markdown"},
        Fixture{"markdown/sample.markdown", "markdown"},
        Fixture{"html/sample.html", "html"},
        Fixture{"html/field-guide.html", "html"},
        Fixture{"sample.htm", "html", "html/sample.html"},
        Fixture{"xhtml/sample.xhtml", "html"},
        Fixture{"pdf/sample.pdf", "pdf"},
        Fixture{"epub/sample.epub", "epub"},
        Fixture{"docx/sample.docx", "docx"},
        Fixture{"docx/formatted.docx", "docx"},
        Fixture{"docx/image.docx", "docx"},
        Fixture{"docx/headers.docx", "docx"},
        Fixture{"docx/bad-header.docx", "docx"},
        Fixture{"docx/numbering.docx", "docx"},
        Fixture{"docx/numbering-overrides.docx", "docx"},
        Fixture{"docx/numbering-missing.docx", "docx"},
        Fixture{"docx/footnotes.docx", "docx"},
        Fixture{"docx/bad-footnotes.docx", "docx"},
        Fixture{"docx/endnotes.docx", "docx"},
        Fixture{"docx/external-links.docx", "docx"},
        Fixture{"docx/sections.docx", "docx"},
        Fixture{"docx/table-span.docx", "docx"},
        Fixture{"docx/table-merge.docx", "docx"},
        Fixture{"docx/table-merge-span.docx", "docx"},
        Fixture{"docx/bad-table-merge.docx", "docx"},
        Fixture{"docx/nested-table.docx", "docx"},
        Fixture{"docx/links.docx", "docx"},
        Fixture{"docx/comments.docx", "docx"},
        Fixture{"docx/bad-comments.docx", "docx"},
        Fixture{"docx/poi-pictures.docx", "docx"},
        Fixture{"docx/christmas-carol.docx", "docx"},
        Fixture{"rtf/sample.rtf", "rtf"},
        Fixture{"rtf/large-control.rtf", "rtf"},
        Fixture{"rtf/styles.rtf", "rtf"},
        Fixture{"rtf/unicode.rtf", "rtf"},
        Fixture{"rtf/table.rtf", "rtf"},
        Fixture{"rtf/destinations.rtf", "rtf"},
        Fixture{"rtf/damaged.rtf", "rtf"},
        Fixture{"rtf/libreoffice.rtf", "rtf"},
        Fixture{"rtf/christmas-carol.rtf", "rtf"},
        Fixture{"xlsx/sample.xlsx", "xlsx"},
        Fixture{"xlsx/navigation.xlsx", "xlsx"},
        Fixture{"xlsx/row-fitting.xlsx", "xlsx"},
        Fixture{"xlsx/geometry.xlsx", "xlsx"},
        Fixture{"xlsx/styles.xlsx", "xlsx"},
        Fixture{"cbz/sample.cbz", "comic"},
        Fixture{"cbz/peppercarrot-ep01.cbz", "comic"},
        Fixture{"cbz/peppercarrot-ep36.cbz", "comic"},
        Fixture{"zip/zip64.zip", "archive"},
        Fixture{"zip/zip-descriptor.zip", "archive"},
        Fixture{"zip/zip-unicode-duplicates.zip", "archive"},
        Fixture{"zip/zipcrypto-encrypted.zip", "archive"},
        Fixture{"zip/zip-damaged-directory.zip", "archive"},
        Fixture{"zip/zip-preview-limit.zip", "archive"},
        Fixture{"zip/project.zip", "archive"},
        Fixture{"tar/field-kit.tar", "archive"},
        Fixture{"gz/field-notes.txt.gz", "archive"},
        Fixture{"gz/field-kit.tar.gz", "archive"},
        Fixture{"tar/pax-field-kit.tar", "archive"},
        Fixture{"exe/console.exe", "binary"},
        Fixture{"elf/field-station.elf", "binary"},
        Fixture{"bin/hex-telemetry.bin", "binary"},
        Fixture{"csv/sample.csv", "table"},
        Fixture{"csv/trailing-quote.csv", "table"},
        Fixture{"csv/field-observations.csv", "table"},
        Fixture{"tsv/sample.tsv", "table"},
        Fixture{"sample.tab", "table", "tsv/sample.tsv"},
        Fixture{"mid/sample.mid", "midi"},
        Fixture{"sample.midi", "midi", "mid/sample.mid"},
        Fixture{"mid/ensemble.mid", "midi"},
        Fixture{"srt/sample.srt", "subtitle"},
        Fixture{"vtt/sample.vtt", "subtitle"},
        Fixture{"vtt/field-notes.vtt", "subtitle"},
        Fixture{"ass/sample.ass", "subtitle"},
        Fixture{"ssa/sample.ssa", "subtitle"},
        Fixture{"lrc/sample.lrc", "subtitle"},
        Fixture{"sub/sample.sub", "subtitle"},
        Fixture{"ttf/arabic.ttf", "font"},
        Fixture{"otf/cjk.otf", "font"},
        Fixture{"otf/damaged.otf", "font"},
        Fixture{"svg/logo.svg", "image"},
        Fixture{"svgz/sample.svgz", "image"},
        Fixture{"svg/dense-solid.svg", "image"},
        Fixture{"svg/watershed-map.svg", "image"},
        Fixture{"bmp/sample.bmp", "image"},
        Fixture{"viewer.dib", "image", "bmp/sample.bmp"},
        Fixture{"dds/imageset-array.dds", "image"},
        Fixture{"exr/imageset-parts.exr", "image"},
        Fixture{"gif/imageset-animation.gif", "image"},
        Fixture{"ico/imageset-icons.ico", "image"},
        Fixture{"jpg/sample.jpg", "image"},
        Fixture{"sample.jpeg", "image", "jpg/sample.jpg"},
        Fixture{"alias.jpe", "image", "jfif/alias.jfif"},
        Fixture{"jfif/alias.jfif", "image"},
        Fixture{"viewer.jif", "image", "jpg/sample.jpg"},
        Fixture{"viewer.jfi", "image", "jpg/sample.jpg"},
        Fixture{"viewer.JPS", "image", "jpg/sample.jpg"},
        Fixture{"ktx2/imageset-array.ktx2", "image"},
        Fixture{"png/sample.png", "image"},
        Fixture{"psd/imageset-layers-0.psd", "image"},
        Fixture{"qoi/sample.qoi", "image"},
        Fixture{"tga/sample.tga", "image"},
        Fixture{"viewer.icb", "image", "tga/sample.tga"},
        Fixture{"viewer.vda", "image", "tga/sample.tga"},
        Fixture{"viewer.vst", "image", "tga/sample.tga"},
        Fixture{"sample.tif", "image", "tiff/imageset-pages-raw.tiff"},
        Fixture{"tiff/imageset-pages-raw.tiff", "image"},
        Fixture{"webp/imageset-animation.webp", "image"},
        Fixture{"webp/synthetic-review.webp", "image"},
        Fixture{"webp/icc-profile.webp", "image"},
        Fixture{"jpg/icc-profile.jpg", "image"},
        Fixture{"webp/icc-profile-mluc.webp", "image"},
        Fixture{"webp/xmp.webp", "image"},
        Fixture{"jpg/xmp.jpg", "image"},
        Fixture{"wav/sample.wav", "sound"},
        Fixture{"flac/sample.flac", "sound"},
        Fixture{"mp3/sample.mp3", "sound"},
        Fixture{"aac/sample.aac", "sound"},
        Fixture{"ac3/sample.ac3", "sound"},
        Fixture{"eac3/sample.eac3", "sound"},
        Fixture{"viewer.ec3", "sound", "eac3/sample.eac3"},
        Fixture{"dts/sample.dts", "sound"},
        Fixture{"dts/huffman.dts", "sound"},
        Fixture{"ogg/sample.ogg", "sound"},
        Fixture{"viewer.oga", "sound", "ogg/sample.ogg"},
        Fixture{"oga/flac.oga", "sound"},
        Fixture{"opus/sample.opus", "sound"},
        Fixture{"mp4/glint-aac-mjpeg.mp4", "video"},
        Fixture{"mp4/synthetic-field.mp4", "video"},
        Fixture{"viewer.m4v", "video", "mp4/glint-aac-mjpeg.mp4"},
        Fixture{"viewer.mov", "video", "mp4/glint-aac-mjpeg.mp4"},
        Fixture{"viewer.mkv", "video", "mkv/ffmpeg-h264-two-aac.mkv"},
        Fixture{"avi/sample.avi", "video"},
        Fixture{"avi/mpeg4-mp3.avi", "video"},
        Fixture{"y4m/sample.y4m", "video"},
        Fixture{"jpg/cmyk.jpg", "image"},
        Fixture{"jpg/progressive.jpg", "image"},
        Fixture{"flac/surround.flac", "sound"},
        Fixture{"eac3/surround.eac3", "sound"},
        Fixture{"opus/hybrid.opus", "sound"},
        Fixture{"viewer.h264.mp4", "video", "mp4/ffmpeg-h264-baseline.mp4"},
        Fixture{"mp4/hevc.mp4", "video"},
        Fixture{"avi/raw.avi", "video"},
        Fixture{"viewer.rv40.mkv", "video", "mkv/rv40-legacy-clock.mkv"},
        Fixture{"json/document.json", "code"},
        Fixture{"xml/sample.xml", "code"},
        Fixture{"py/sample.py", "code"},
        Fixture{"swg/sample.swg", "code"},
        Fixture{"rst/sample.rst", "text"},
        Fixture{"ttc/arabic.ttc", "font"},
        Fixture{"ttc/arabic-partial.ttc", "font"},
        Fixture{"pptx/sample.pptx", "pptx"},
        Fixture{"ppsx/sample.ppsx", "pptx"},
        Fixture{"pptm/macros.pptm", "pptx"},
        Fixture{"docm/macros.docm", "docx"},
        Fixture{"xlsm/macros.xlsm", "xlsx"},
        Fixture{"odt/sample.odt", "odt"},
        Fixture{"odt/legacy-manifest.odt", "odt"},
        Fixture{"odt/christmas-carol.odt", "odt"},
        Fixture{"odt/image.odt", "odt"},
        Fixture{"ods/sample.ods", "ods"},
        Fixture{"ods/manifest-only.ods", "ods"},
        Fixture{"ods/number-formats.ods", "ods"},
        Fixture{"ods/number-styles.ods", "ods"},
        Fixture{"ods/navigation.ods", "ods"},
        Fixture{"ods/monthly-budget.ods", "ods"},
        Fixture{"odp/sample.odp", "odp"},
        Fixture{"odp/poi-sample.odp", "odp"},
        Fixture{"odp/watershed.odp", "odp"},
        Fixture{"odg/sample.odg", "odg"},
        Fixture{"fodg/sample.fodg", "odg"},
        Fixture{"odg/shapes.odg", "odg"},
        Fixture{"fodg/shapes.fodg", "odg"},
        Fixture{"jar/sample.jar", "archive"},
        Fixture{"pdf/object-stream.pdf", "pdf"},
        Fixture{"pdf/rotation.pdf", "pdf"},
        Fixture{"pdf/jpeg.pdf", "pdf"},
        Fixture{"pdf/mixed-text-scan.pdf", "pdf"},
        Fixture{"pdf/ccitt.pdf", "pdf"},
        Fixture{"docx/runs.docx", "docx"},
        Fixture{"docx/damaged.docx", "docx"},
        Fixture{"xlsx/inline.xlsx", "xlsx"},
        Fixture{"xlsx/damaged.xlsx", "xlsx"},
        Fixture{"cbz/nested.cbz", "comic"},
        Fixture{"epub/nested.epub", "epub"},
        Fixture{"epub/damaged.epub", "epub"},
        Fixture{"apng/imageset-animation.apng", "image"},
        Fixture{"cur/sample.cur", "image"},
        Fixture{"pptx/slides.pptx", "pptx"},
        Fixture{"pptx/damaged.pptx", "pptx"},
        Fixture{"rtf/alternate-picture.rtf", "rtf"},
        Fixture{"xlsx/default-styles.xlsx", "xlsx"},
        Fixture{"xlsx/empty-cells.xlsx", "xlsx"},
        Fixture{"xlsx/formats.xlsx", "xlsx"},
        Fixture{"pptx/formatted.pptx", "pptx"},
        Fixture{"xlsx/formulas.xlsx", "xlsx"},
        Fixture{"pptx/geometry.pptx", "pptx"},
        Fixture{"epub/navigation.epub", "epub"},
        Fixture{"epub/navigation-ncx.epub", "epub"},
        Fixture{"docx/pagebreak.docx", "docx"},
        Fixture{"pptx/pictures.pptx", "pptx"},
        Fixture{"rtf/pictures.rtf", "rtf"},
        Fixture{"xlsx/sparse-rows.xlsx", "xlsx"},
        Fixture{"docx/styles.docx", "docx"},
        Fixture{"xlsx/wide-column.xlsx", "xlsx"},
        Fixture{"epub/christmas-carol.epub", "epub"},
        Fixture{"docx/poi-sample.docx", "docx"},
        Fixture{"xlsx/monthly-budget.xlsx", "xlsx"},
        Fixture{"pptx/poi-sample.pptx", "pptx"},
        Fixture{"pdf/openmp-reference.pdf", "pdf"},
        Fixture{"png/archive-icons.png", "image"},
        Fixture{"zip/archive.zip", "archive"},
        Fixture{"comic.cbz", "comic", "cbz/sample.cbz"},
        Fixture{"mid/groove.mid", "midi"},
        Fixture{"hex/sample.hex", "text"},
        Fixture{"html/page.html", "html"},
        Fixture{"srt/reading.srt", "subtitle"},
        Fixture{"ipynb/field-notes.ipynb", "notebook"},
        Fixture{"ipynb/field-display.ipynb", "notebook"}]
    let registry = createViewerPluginRegistry()
    for ref item in Cases
    {
        let isAlias = item.aliasOf.count != 0
        let path    = isAlias ? isolatedScopeFixture(item.aliasOf, asName: item.name) : scopeTestFixturePath(item.name)
        defer if isAlias
        {
            discardIsolatedScopeFixture(path)
        }

        Swag.require(File.exists(path), item.name)
        let choices = registry.choices(path)
        Swag.require(not choices.isEmpty() and choices[0].key == item.viewer, item.name)
    }
}

// Dense painted contours retain the hole and appear throughout the image.
#test
{
    let source    = scopeTestFixturePath("svg/dense-solid.svg")
    let image     = expect Picture.loadViewerImage(source)
    let thumbnail = expect Picture.loadThumbnail(source, 84)
    for raster in [image, thumbnail]
    {
        Swag.require(raster.width == 76 and raster.height == 84)
        var ink: u64
        for y in raster.height
        {
            for x in raster.width where raster.pixelColor(x, y).a == 255
            {
                ink += 1
            }
        }

        Swag.require(ink == 528 * 4 + 12 * 12 - 6 * 6)
    }
}

private func requireStereoSignal(sound: *const SoundFile, encoding: SoundFileEncoding, sampleRate: u32)
{
    Swag.require(sound.sampleEncoding() == encoding and
                 sound.sampleRateHz() == sampleRate and
                 sound.numChannels() == 2)
    var channels: [2] bool
    var count:    u64
    let frames = Math.min(sound.sampleFrameCount(), cast(u64, sampleRate) / 4)
    expect sound.decodePcm16(0, frames, func|ref channels, ref count|(samples)
    {
        for sample, index in samples where sample
        {
            channels[index % 2] = true
        }

        count += samples.count
        return true
    })
    Swag.require(count == frames * 2 and channels[0] and channels[1])
}

// The two packet formats preserve a decodable stereo signal.
#test
{
    let dts  = expect SoundFile.load(scopeTestFixturePath("dts/huffman.dts"))
    let flac = expect SoundFile.load(scopeTestFixturePath("oga/flac.oga"))
    requireStereoSignal(ref dts, .Dts, 44_100)
    requireStereoSignal(ref flac, .Flac, 44_100)
}

// The picture and the Layer III track both reach the viewer through the AVI reader.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("avi/mpeg4-mp3.avi"), false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "video")
    let view = assume cast(*Film.Panel, window.currentView)
    waitForVideoFrame(view)
    waitForVideoAudio(view, 1)
    Swag.require(view.hasFrame and view.video.width() == 64 and view.video.height() == 48)
    requireStereoSignal(unwrap view.audio, .Mp3, 48_000)
}

// Pixel variants are actual decodable images, including hand-authored QOI and renamed aliases.
#test
{
    const Cases: [23] string = [
        "bmp/sample.bmp", "dds/imageset-array.dds", "exr/imageset-parts.exr", "gif/imageset-animation.gif",
        "ico/imageset-icons.ico", "jpg/sample.jpg", "jfif/alias.jfif", "ktx2/imageset-array.ktx2", "png/sample.png",
        "psd/imageset-layers-0.psd", "qoi/sample.qoi", "tga/sample.tga", "tiff/imageset-pages-raw.tiff",
        "webp/imageset-animation.webp", "jpg/cmyk.jpg", "jpg/progressive.jpg", "apng/imageset-animation.apng",
        "cur/sample.cur", "webp/icc-profile.webp", "jpg/icc-profile.jpg",
        "webp/icc-profile-mluc.webp", "webp/xmp.webp", "jpg/xmp.jpg"]
    for name in Cases
    {
        let image = catch Image.load(scopeTestFixturePath(name))
        {
            Swag.require(false, name)
            continue
        }

        Swag.require(image.isValid(), name)
    }

    const Aliases = [{source: "tiff/imageset-pages-raw.tiff", name: "sample.tif"},
                     {source: "jpg/sample.jpg", name: "sample.jpeg"},
                     {source: "jfif/alias.jfif", name: "alias.jpe"}]
    for fixtureAlias in Aliases
    {
        let path = isolatedScopeFixture(fixtureAlias.source, asName: fixtureAlias.name)
        defer discardIsolatedScopeFixture(path)
        let image = expect Image.load(path)
        Swag.require(image.isValid(), fixtureAlias.name)
    }

    let qoi = expect Image.load(scopeTestFixturePath("qoi/sample.qoi"))
    Swag.require(qoi.width == 2 and qoi.height == 2)
    Swag.require(qoi.pixelColor(0, 0) == Color{r: 30, g: 92, b: 150, a: 255})
    Swag.require(qoi.pixelColor(1, 0) == Color{r: 232, g: 174, b: 57, a: 255})
    Swag.require(qoi.pixelColor(0, 1) == Color{r: 58, g: 145, b: 96, a: 255})
    Swag.require(qoi.pixelColor(1, 1) == Color{r: 176, g: 76, b: 85, a: 192})

    var cursor = expect ImageReader.load(scopeTestFixturePath("cur/sample.cur"))
    Swag.require(cursor.info.frames.count == 2)
    let largeCursor = expect cursor.read(0)
    let smallCursor = expect cursor.read(1)
    Swag.require(largeCursor.width == 4 and largeCursor.height == 4)
    Swag.require(smallCursor.width == 2 and smallCursor.height == 2)

    let icons = expect Image.load(scopeTestFixturePath("png/archive-icons.png"))
    Swag.require(icons.width == 48 and icons.height == 16)
    Swag.require(icons.pixelColor(4, 9) == Color{r: 244, g: 184, b: 54, a: 255})
    Swag.require(icons.pixelColor(20, 6) == Color{r: 44, g: 121, b: 157, a: 255})
    Swag.require(icons.pixelColor(36, 6) == Color{r: 74, g: 139, b: 85, a: 255})
}
