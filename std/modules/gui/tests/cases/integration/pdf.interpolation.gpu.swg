#global private

using Core, Pixel, Pdf

func renderPdfImages(renderer: IRenderer, entry: *PdfResidentPage, scale: f32)->Image
{
    var target = renderer.createRenderTarget(32, 24)
    defer renderer.deleteRenderTarget(ref target)
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.clear(Argb.White)

    let textures = func|entry, renderer|(item: *const Pdf.Item, slot: u64, size: PageImageSize)->Texture => entry.textureFor(renderer, item, slot, size)
    let box      = Math.Rectangle{0, 0, entry.page.width * scale, entry.page.height * scale}
    let white    = Color.fromArgb(Argb.White)
    expect entry.paintFitted(ref painter, null, box, {scale, 0, 0, scale, 0, 0}, scale, scale, white, white, textures)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(ref target, 0, 0, 32, 24)
}

// Minification must retain narrow strokes in a scan. A smooth enlargement must begin at
// the first source sample and keep its phase after the cached texture changes size.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const GrayImage = "/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /BitsPerComponent 8"
    const Marks     = "q 1 0 0 1 0 3 cm /Scan Do Q q 3 0 0 3 3 1 cm /Smooth Do Q q 0 1 -1 0 2 3 cm /Scan Do Q"
    var scan: [64] u8
    for i in scan.count
    {
        scan[i] = i % 4 == 3 ? 255_u8 : 0_u8
    }

    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Format.toString("% /Width 8 /Height 8", GrayImage).toString(), scan)
    addStreamObject(ref objects, 6, Format.toString("% /Width 2 /Height 2 /Interpolate true", GrayImage).toString(), [0_u8, 255, 0, 255])
    let bytes  = singlePagePdf("/XObject << /Scan 5 0 R /Smooth 6 0 R >>", cast([..] const u8, Marks), objects.toSlice(), "[0 0 8 4]")
    var source = expect Document.decode(bytes.toSlice())
    var entry: PdfResidentPage
    entry.page = #move source.pages[0]
    entry.prepareTextures()

    let device = expect Gpu.VulkanDevice.open()
    defer Gpu.VulkanDevice.close(device)
    var backend = expect RenderGpu.create(device)
    let renderer: IRenderer = ref backend
    var context = expect renderer.createContext(32, 24)
    defer renderer.deleteContext(ref context)
    renderer.setCurrentContext(context)
    renderer.init()
    defer entry.releaseTextures(renderer)

    let fitted   = renderPdfImages(renderer, ref entry, 2)
    let coverage = fitted.pixelColor(0, 0).r
    Swag.require(coverage >= 63 and coverage <= 65, "the fitted scan preserves one quarter white coverage")
    let turned = fitted.pixelColor(2, 0).r
    Swag.require(turned >= 63 and turned <= 65, "the quarter-turn scan preserves the same coverage")
    let smooth = fitted.pixelColor(7, 2).r
    Swag.require(smooth >= 84 and smooth <= 86, "the enlargement samples one third of the next source pixel")
    Swag.require(entry.textures[0].width == 2 and entry.textures[1].width == 6 and entry.textures[2].width == 2)

    discard renderPdfImages(renderer, ref entry, 3)
    Swag.require(entry.textures[0].width == 3 and entry.textures[1].width == 9)
    let returned = renderPdfImages(renderer, ref entry, 2)
    Swag.require(Slice.equals(fitted.pixels.toSlice(), returned.pixels.toSlice()))
}
