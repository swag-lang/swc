#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

private const SvgCover    = """

    <!DOCTYPE html>
    <html xmlns:epub="http://www.idpf.org/2007/ops"><body epub:type="cover">
    <svg viewBox="0 0 240 360" width="100%" height="100%">
    <image width="240" height="360" href="../../outside.png" />
    </svg></body></html>

    """
private const RasterCover = """

    <html xmlns:epub="http://www.idpf.org/2007/ops"><body epub:type="cover">
    <img src="jacket.png" /></body></html>

    """
private const CoverColor  = 0xFF229D5C

private func coverBook(source: string, hasRaster: bool)->String
{
    const Container = "<container><rootfiles><rootfile full-path='OPS/book.opf'/></rootfiles></container>"
    const Manifest  = """

        <package><metadata><title>Cover test</title></metadata><manifest>
        <item id='cover' href='jacket.png' media-type='image/png' properties='cover-image'/>
        <item id='front' href='front.xhtml' media-type='application/xhtml+xml'/>
        <item id='next' href='next.xhtml' media-type='application/xhtml+xml'/></manifest>
        <spine><itemref idref='front'/><itemref idref='next'/></spine></package>

        """
    const Chapter   = "<html><body><p>First reading passage</p></body></html>"
    var bitmap = Image.create(240, 360, .RGB8)
    bitmap.visitPixels()
    {
        pix[0] = 0x22
        pix[1] = 0x9D
        pix[2] = 0x5C
    }

    let encoded = expect bitmap.encodeToBytes("jacket.png")
    let files: [6] StoredZipFile = [
        {name: "mimetype",               bytes: cast([..] const u8, "application/epub+zip")},
        {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
        {name: "OPS/book.opf",           bytes: cast([..] const u8, Manifest)},
        {name: "OPS/front.xhtml",        bytes: cast([..] const u8, source)},
        {name: "OPS/next.xhtml",         bytes: cast([..] const u8, Chapter)},
        {name: "OPS/jacket.png",         bytes: encoded.toSlice()}]
    let archive = storedZipBytes(files[until (hasRaster ? files.count : files.count - 1)])
    let path    = Testing.tempFilePath("scope-epub-cover-", ".epub")
    expect File.writeAllBytes(path, archive.toSlice())
    return path
}

private func coverExtent(image: *const Image)->Math.Rectangle
{
    var left   = image.width
    var right  = 0_s32
    var top    = image.height
    var bottom = 0_s32
    for y in image.height
    {
        for x in image.width where image.pixelColor(cast(s32, x), cast(s32, y)).argb == CoverColor
        {
            left   = Math.min(left, cast(s32, x))
            right  = Math.max(right, cast(s32, x) + 1)
            top    = Math.min(top, cast(s32, y))
            bottom = Math.max(bottom, cast(s32, y) + 1)
        }
    }

    if right <= left or bottom <= top
    {
        return {}
    }

    return {cast(f32, left), cast(f32, top), cast(f32, right - left), cast(f32, bottom - top)}
}

// An SVG-only cover may use the declared image; an ordinary raster cover stays authored.
#test
{
    for source, index in [SvgCover, RasterCover]
    {
        let path = coverBook(source, true)
        defer discard catch File.delete(path)
        var host: HeadlessHost

        // Keep the entire 240 x 360 authored image above the reserved page controls.
        // The substitute still has to fit a shorter viewport.
        let window = framedViewerWindow(ref host, path, true, width: 1000, height: index == 0 ? 480 : 608)
        let panel  = assume cast(*Epub.Panel, window.instances[window.activeChoiceIndex].view)
        let view   = unwrap panel.view
        let frame  = host.render(window)
        let shape  = coverExtent(ref frame)
        Swag.require(panel.chapter == 0 and panel.book.chapters[0].path == "OPS/front.xhtml")
        Swag.require(shape.width > 40 and Math.abs(shape.width * 3 - shape.height * 2) <= 6,
                     Format.toString("Cover % measured % by % in state %", index, shape.width, shape.height, panel.book.coverFallback.status))
        if index == 0
        {
            Swag.require(panel.book.coverFallback.status == .Ready and view.findText(Epub.texts().ui_CoverSubstitute))
            Swag.require(Math.abs(shape.horzCenter() - cast(f32, frame.width) * 0.5) <= 2)
            var reading: ViewerReadingState
            reading.capture(ref window.instances[window.activeChoiceIndex], "epub", "")
            Swag.require(reading.fileIdentity == viewerFileIdentity(path) and reading.epubChapter == 0)
        }
        else
        {
            Swag.require(panel.book.coverFallback.status == .None)
        }

        panel.turn(1)
        completeQueuedViewerFile(ref host, window)
        Swag.require(panel.chapter == 1 and panel.view.findText("First reading passage"))
        panel.turn(-1)
        completeQueuedViewerFile(ref host, window)
        Swag.require(panel.chapter == 0)
    }
}

// A missing declared image shows its specific status and still opens the next chapter.
#test
{
    let path = coverBook(SvgCover, false)
    defer discard catch File.delete(path)
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 640, height: 400)
    let panel  = assume cast(*Epub.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(panel.chapter == 0 and panel.book.coverFallback.status == .Missing)
    Swag.require((unwrap panel.view).findText(Epub.texts().ui_CoverMissing))
    panel.turn(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1 and panel.view.findText("First reading passage"))
}

// Authored prose beside an SVG remains ordinary chapter content.
#test
{
    Swag.require(Epub.isSvgCoverDocument(SvgCover))
    Swag.require(not Epub.isSvgCoverDocument(RasterCover))
    Swag.require(not Epub.isSvgCoverDocument("""

        <html xmlns:epub="http://www.idpf.org/2007/ops"><body epub:type="cover">
        <svg/><p>Authored cover caption</p></body></html>

        """))
}

private const CalibreRasterCover = """

    <html xmlns="http://www.w3.org/1999/xhtml">
    <head><meta name="calibre:cover" content="true"/><title>Authored jacket</title>
    <style>body{text-align:center;padding:0;margin:0}</style></head>
    <body><div><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
    width="100%" height="100%" viewBox="0 0 240 360" preserveAspectRatio="none">
    <image width="240" height="360" xlink:href="jacket.png"/></svg></div></body></html>

    """

#test
{
    let path = coverBook(CalibreRasterCover, true)
    defer discard catch File.delete(path)
    var host: HeadlessHost

    let window = framedViewerWindow(ref host, path, true, width: 900, height: 490)
    let panel  = assume cast(*Epub.Panel, window.instances[window.activeChoiceIndex].view)
    let view   = unwrap panel.view
    let frame  = host.render(window)
    let shape  = coverExtent(ref frame)
    Swag.require(panel.chapter == 0 and
                 panel.book.calibreRasterCover and
                 panel.book.coverFallback.status == .None)
    Swag.require(view.documentFacts().title == "Authored jacket")
    Swag.require((expect File.readAllText(panel.currentPath)) == CalibreRasterCover)
    Swag.require(shape.width > 100 and Math.abs(shape.width * 3 - shape.height * 2) <= 8)
    Swag.require(shape.height < frame.height - 16 and Math.abs(shape.horzCenter() - cast(f32, frame.width) * 0.5) <= 3,
                 Format.toString("Cover bounds %, frame %x%", shape, frame.width, frame.height))

    panel.turn(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1 and panel.view.findText("First reading passage"))
    panel.turn(-1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 0 and panel.view.documentFacts().title == "Authored jacket")
}

#test
{
    let external = Testing.tempFilePath("scope-epub-outside-cover-", ".png")
    defer discard catch File.delete(external)
    var image = Image.create(8, 12, .RGB8)
    image.visitPixels()
    {
        pix[0] = 0x22
        pix[1] = 0x9D
        pix[2] = 0x5C
    }

    expect File.writeAllBytes(external, (expect image.encodeToBytes("outside.png")).toSlice())
    var escaped = String.from(CalibreRasterCover)
    let href    = Format.toString("../../swag-tests/%", Path.fileName(external.toString()) orelse "outside.png")
    escaped.replace("jacket.png", href.toString())
    let path = coverBook(escaped.toString(), false)
    defer discard catch File.delete(path)
    var host: HeadlessHost

    let window  = framedViewerWindow(ref host, path, true, width: 640, height: 400)
    let panel   = assume cast(*Epub.Panel, window.instances[window.activeChoiceIndex].view)
    let frame   = host.render(window)
    let outside = Path.combine(unwrap Path.directoryName(panel.book.root), "swag-tests", unwrap Path.fileName(external))
    Swag.require(File.exists(outside) and not Directory.exists(panel.book.root))
    Swag.require(panel.book.calibreRasterCover and coverExtent(ref frame).isEmpty())
    var caption = String.from(CalibreRasterCover)
    caption.replace("</div></body>", "</div><p>Front matter stays in XHTML.</p></body>")
    Swag.require(not Epub.isCalibreRasterCover(caption.toString()))
}

// A camera jacket recorded on its side is upright in the thumbnail and in the substitute page.
#test
{
    // A little-endian TIFF header whose only entry asks for a quarter turn.
    const Tiff = [0x49_u8, 0x49_u8, 0x2A_u8, 0x00_u8, 0x08_u8, 0x00_u8, 0x00_u8, 0x00_u8,
                  0x01_u8, 0x00_u8,
                  0x12_u8, 0x01_u8, 0x03_u8, 0x00_u8, 0x01_u8, 0x00_u8, 0x00_u8, 0x00_u8, 0x06_u8, 0x00_u8, 0x00_u8, 0x00_u8,
                  0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8]
    var jacket = Image.create(40, 20, .RGB8)
    var record: ImageMetadata
    record.signature = 1
    record.tag       = "Exif"
    for byte in Tiff
    {
        record.value.add(byte)
    }

    jacket.metadata.add(#move record)
    let encoded = expect jacket.encodeToBytes("jacket.jpg")

    const Container = "<container><rootfiles><rootfile full-path='book.opf'/></rootfiles></container>"
    const Manifest  = """

        <package><metadata><title>Turned</title></metadata><manifest>
        <item id='cover' href='jacket.jpg' media-type='image/jpeg' properties='cover-image'/>
        <item id='front' href='front.xhtml' media-type='application/xhtml+xml'/></manifest>
        <spine><itemref idref='front'/></spine></package>

        """
    let files: [5] StoredZipFile = [
        {name: "mimetype",               bytes: cast([..] const u8, "application/epub+zip")},
        {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
        {name: "book.opf",               bytes: cast([..] const u8, Manifest)},
        {name: "front.xhtml",            bytes: cast([..] const u8, SvgCover)},
        {name: "jacket.jpg",             bytes: encoded.toSlice()}]
    let archive = storedZipBytes(files)
    let path    = Testing.tempFilePath("scope-epub-turned-cover-", ".epub")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, archive.toSlice())

    let thumbnail = expect Epub.loadThumbnail(path, 256)
    Swag.require(thumbnail.width == 20 and thumbnail.height == 40)

    let zip      = expect Archive.Zip.load(path)
    let fallback = Epub.loadCoverFallback(path, "jacket.jpg", "Turned", ref zip)
    Swag.require(fallback.status == .Ready and fallback.width == 20 and fallback.height == 40)
}
