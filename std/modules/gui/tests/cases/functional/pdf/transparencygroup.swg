using Core, Core.Math, Pixel, Pdf

private func requireIsolatedPixel(actual: Color, r, g, b: s32)
{
    const Tolerance = 5
    Swag.require(actual.a == 255 and
                 Math.abs(cast(s32, actual.r) - r) <= Tolerance and
                 Math.abs(cast(s32, actual.g) - g) <= Tolerance and
                 Math.abs(cast(s32, actual.b) - b) <= Tolerance,
                 Format.toString("RGB % % % should be near % % %", actual.r, actual.g, actual.b, r, g, b))
}

// Samples captured with Poppler's pdftoppm at 72 DPI. They are away from edges,
// and distinguish backdrop blending, accumulated alpha, outer masking and clipping.
private func requireIsolatedPage(image: *const Image)
{
    requireIsolatedPixel(image.pixelColor(18, 48), 255, 191, 0)
    requireIsolatedPixel(image.pixelColor(36, 48), 191, 159, 64)
    requireIsolatedPixel(image.pixelColor(38, 36), 158, 143, 31)
    requireIsolatedPixel(image.pixelColor(65, 36), 191, 191, 0)
    requireIsolatedPixel(image.pixelColor(101, 48), 158, 110, 96)
    requireIsolatedPixel(image.pixelColor(101, 36), 109, 86, 47)
    requireIsolatedPixel(image.pixelColor(133, 36), 255, 255, 0)
    requireIsolatedPixel(image.pixelColor(168, 48), 191, 159, 64)
    requireIsolatedPixel(image.pixelColor(185, 48), 255, 255, 0)
    requireIsolatedPixel(image.pixelColor(33, 95), 172, 255, 0)
    requireIsolatedPixel(image.pixelColor(36, 118), 171, 130, 0)
}

#test
{
    let fileName = guiTestFixturePath("pdf-isolated-groups.pdf")
    var reader   = expect Reader.open(fileName)
    var page     = expect reader.loadPage(0, includeLinks: true)
    Swag.require(page.omissions.isEmpty())
    let image = expect reader.renderPage(0)
    requireIsolatedPage(ref image)

    // Exporting a zoomed region uses the same group result and samples.
    let region = expect reader.renderPage(0, {sourceRect: {70, 22, 65, 40}, scale: 2})
    requireIsolatedPixel(region.pixelColor(62, 52), 158, 110, 96)
    requireIsolatedPixel(region.pixelColor(62, 28), 109, 86, 47)
    Swag.require(page.links.count == 1 and page.links[0].uri == "https://example.com/")
    let indexed   = TextIndex.build(ref page)
    let extracted = expect reader.loadPageText(0)
    Swag.require(Utf8.contains(indexed.text.toString(), "Group text") and indexed.text == extracted)

    // Saving a decoded document keeps the appearance and the invisible searchable runs.
    let bytes   = expect File.readAllBytes(fileName)
    let doc     = expect Document.decode(bytes.toSlice())
    let encoded = expect doc.encode()
    let saved   = expect Document.decode(encoded.toSlice())
    let result  = expect saved.editPage(0).render()
    requireIsolatedPage(ref result)
    Swag.require(TextIndex.build(saved.editPage(0), includeRuns: false).text == indexed.text)
}

private func viewSample(host: *Testing.HeadlessHost, view: *PdfView, x, y: f32)->Color
{
    let image   = host.render()
    let page    = pdfPageRectOnScreen(view, 0)
    let scale   = view.effectiveZoom()
    let surface = view.canvas.localToSurface(Math.Point{page.x + x * scale, page.y + y * scale})
    return image.pixelColor(cast(s32, surface.x), cast(s32, surface.y))
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 450)
    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    expect view.open(guiTestFixturePath("pdf-isolated-groups.pdf"))
    settlePdfView(ref host, view)
    requireIsolatedPixel(viewSample(ref host, view, 36, 48), 191, 159, 64)
    Swag.require(view.findText("Group text") and view.selectedText() == "Group text")

    view.setZoom(5)
    view.scroll.setScrollPos(0, 0)
    settlePdfView(ref host, view)
    requireIsolatedPixel(viewSample(ref host, view, 36, 48), 191, 159, 64)
    let entry = unwrap view.cache.resident(0)
    Swag.require(entry.tiles.count() > 0)
}

// A long, thin group is reduced to the side limit, and repeated instances share one page
// budget. Partial reads report exhaustion and still render the following illustration.
#test
{
    var extra: Array!{u8}
    addStreamObject(ref extra,
                    5,
                    "/Type /XObject /Subtype /Form /BBox [0 0 2600 4] /Group << /S /Transparency /I true /CS /DeviceRGB >>",
                    cast([..] const u8, "0 0 1 rg 0 0 2600 4 re f"))
    addObject(ref extra, 6, "<< /Type /ExtGState /ca .75 >>")
    var content: String = "/Long Do q /Partial gs\n"
    for _ in 257
    {
        content += "/Long Do\n"
    }

    content += "Q 1 0 0 rg 10 5 10 4 re f"
    let bytes = singlePagePdf("/XObject << /Long 5 0 R >> /ExtGState << /Partial 6 0 R >>", cast([..] const u8, content.toString()), extra.toSlice(), "[0 0 2600 10]")
    let path  = Testing.tempFilePath("pdf-group-budget-", ".pdf")
    discard expect File.writeAllBytes(path, bytes.toSlice())
    defer discard catch File.delete(path)

    var reader = expect Reader.open(path)
    var page   = expect reader.loadPage(0, allowPartial: true)
    Swag.require(page.omissions.count == 1 and
                 page.omissions[0].kind == .Form and
                 page.omissions[0].cause == .Unsupported)
    Swag.require(page.items[0].kind == .Path)
    let raster = unwrap page.items[1].imageValue()
    Swag.require(raster.width >= 2047 and raster.width <= 2048)
    let rendered = expect page.render()
    Swag.require(rendered.pixelColor(15, 3).argb == Argb.Red)
}
