using Core, Core.Math, Pixel, Pdf

private func requireShadingColor(pixel: Color, r, g, b: s32)
{
    const Tolerance = 7
    Swag.require(pixel.a == 255 and
                 Math.abs(cast(s32, pixel.r) - r) <= Tolerance and
                 Math.abs(cast(s32, pixel.g) - g) <= Tolerance and
                 Math.abs(cast(s32, pixel.b) - b) <= Tolerance,
                 Format.toString("RGB % % % should be near % % %", pixel.r, pixel.g, pixel.b, r, g, b))
}

// Samples away from edges in Poppler 26.05.0. The left triangle uses an axial pattern through
// an alpha mask, the upper right draws a radial ring through a luminosity mask, and the lower
// right uses a radial pattern under the mask around a nonisolated group.
private func requireMaskedShadingPixels(image: *const Image, scale: s32)
{
    requireShadingColor(image.pixelColor(26 * scale, 31 * scale), 250, 210, 214)
    requireShadingColor(image.pixelColor(75 * scale, 49 * scale), 163, 128, 209)
    requireShadingColor(image.pixelColor(150 * scale, 36 * scale), 183, 222, 191)
    requireShadingColor(image.pixelColor(180 * scale, 36 * scale), 77, 160, 92)
    requireShadingColor(image.pixelColor(152 * scale, 101 * scale), 188, 188, 207)

    // The radial ramp is steep here. At 72 dpi the paint samples the half-point
    // center, corresponding to Poppler's (363, 221) pixel at 144 dpi.
    if scale == 1
    {
        requireShadingColor(image.pixelColor(181, 110), 102, 109, 191)
    }
    else
    {
        requireShadingColor(image.pixelColor(181 * scale, 110 * scale), 108, 114, 185)
    }

    Swag.require(image.pixelColor(75 * scale, 31 * scale).argb == Argb.White)
    Swag.require(image.pixelColor(166 * scale, 32 * scale).argb == Argb.White)
    Swag.require(image.pixelColor(165 * scale, 109 * scale).argb == Argb.White)
    Swag.require(image.pixelColor(192 * scale, 109 * scale).argb == Argb.White)
}

#test
{
    let fileName = guiTestFixturePath("masked-shading-fills.pdf")
    var reader   = expect Reader.open(fileName)
    var page     = expect reader.loadPage(0, allowPartial: true)
    Swag.require(page.omissions.isEmpty() and page.items.count == 3)
    let preview = expect page.render()
    requireMaskedShadingPixels(ref preview, 1)

    // Scope exports the page via the same raster renderer and PNG encoder.
    let exported = expect reader.renderPage(0, {scale: 2})
    let png      = expect Png.encodeToBytes(exported)
    let decoded  = expect Png.decode(png.toSlice())
    Swag.require(decoded.width == 440 and decoded.height == 280)
    requireMaskedShadingPixels(ref decoded, 2)

    // A rewritten PDF keeps both the color and the mask on its raster image.
    let bytes    = expect File.readAllBytes(fileName)
    let doc      = expect Document.decode(bytes.toSlice())
    let saved    = expect doc.encode()
    let reloaded = expect Document.decode(saved.toSlice())
    let raster   = expect reloaded.editPage(0).render()
    requireMaskedShadingPixels(ref raster, 1)
}

private func shadingViewPixel(image: *const Image, view: *PdfView, x, y: f32)->Color
{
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
    expect view.open(guiTestFixturePath("masked-shading-fills.pdf"))
    settlePdfView(ref host, view)
    let fitted = host.render()
    requireShadingColor(shadingViewPixel(ref fitted, view, 75, 49), 163, 128, 209)
    requireShadingColor(shadingViewPixel(ref fitted, view, 180, 36), 77, 160, 92)
    requireShadingColor(shadingViewPixel(ref fitted, view, 181, 110), 104, 111, 189)
    Swag.require(shadingViewPixel(ref fitted, view, 165, 109).argb == Argb.White)

    view.setZoom(5)
    view.scroll.setScrollPos(0, 0)
    settlePdfView(ref host, view)
    let tiled = host.render()
    requireShadingColor(shadingViewPixel(ref tiled, view, 75, 49), 163, 128, 209)
    let entry = unwrap view.cache.resident(0)
    Swag.require(entry.tiles.count() > 0)
}

// Enough cheap masked marks exhaust the raster count. The over-budget shading stays
// hidden, as does a shading under an unreadable mask. Later ordinary marks still paint.
#test
{
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 2 0] /BBox [0 0 2 2] /Function << /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [1 0 0] /N 1 >> >>")
    addStreamObject(ref objects,
                    6,
                    "/Type /XObject /Subtype /Form /BBox [0 0 200 100] /Group << /S /Transparency /I true /CS /DeviceGray >>",
                    cast([..] const u8, "0.5 g 0 0 200 100 re f"))
    addStreamObject(ref objects,
                    7,
                    "/Type /XObject /Subtype /Form /BBox [0 0 200 100] /Filter /UnreadableMask",
                    cast([..] const u8, "0.5 g 0 0 200 100 re f"))
    const Resources = "/Shading << /Red 5 0 R >> /ExtGState << /M << /SMask << /S /Luminosity /G 6 0 R >> >> /Broken << /SMask << /S /Alpha /G 7 0 R >> >> >>"
    var content: String = "q /M gs "
    for _ in 256
    {
        content += "/Red sh\n"
    }

    content += "1 0 0 1 10 0 cm /Red sh Q q /Broken gs 1 0 0 1 15 0 cm /Red sh Q 0 0 1 rg 20 0 3 3 re f"
    let bytes = singlePagePdf(Resources, cast([..] const u8, content.toString()), objects.toSlice())
    let path  = Testing.tempFilePath("pdf-masked-shading-budget-", ".pdf")
    discard expect File.writeAllBytes(path, bytes.toSlice())
    defer discard catch File.delete(path)

    var reader = expect Reader.open(path)
    var page   = expect reader.loadPage(0, allowPartial: true)
    Swag.require(page.omissions.count == 2 and page.axialShadings.isEmpty())
    for omission in page.omissions
    {
        Swag.require(omission.kind == .SoftMask and omission.cause == .Unsupported)
    }

    Swag.require(page.omissions[0].bounds == Math.Rectangle{10, 98, 2, 2})
    Swag.require(page.omissions[1].bounds == Math.Rectangle{15, 98, 2, 2})
    let raster = expect page.render()
    Swag.require(raster.pixelColor(1, 99).argb == Argb.Red)
    Swag.require(raster.pixelColor(11, 99).argb == Argb.White)
    Swag.require(raster.pixelColor(16, 99).argb == Argb.White)
    Swag.require(raster.pixelColor(21, 99).argb == Argb.Blue)
}
