#global if #command == Swag.CompilerCommand.Test

using Core, Core.Math, Pixel, Pdf

// A concentric radial mark keeps its inner radius, placement and clips when saved.
#test
{
    const Definition = """
        << /ShadingType 3 /ColorSpace /DeviceGray /BBox [0 0 40 40]
           /Coords [15 15 5 15 15 20] /Extend [true true]
           /Function << /FunctionType 2 /Domain [0 1] /N 1 /C0 [0.2] /C1 [0.8] >> >>
        """
    const Content    = "q 25 0 95 100 re W n 2 0 0 2 20 10 cm /R sh Q"
    var extra: Array!{u8}
    addObject(ref extra, 5, Definition)
    let bytes    = singlePagePdf("/Shading << /R 5 0 R >>", cast([..] const u8, Content), extra.toSlice())
    let document = expect Document.decode(bytes.toSlice())
    let page     = document.editPage(0)
    Swag.require(page.items.count == 1)
    let image  = expect page.render()
    let middle = image.pixelColor(75, 60)
    Swag.require(image.pixelColor(50, 60).r == 51 and image.pixelColor(55, 60).r == 51)
    Swag.require(middle.r >= 126 and middle.r <= 132 and middle.r == middle.g and middle.r == middle.b)
    Swag.require(image.pixelColor(94, 60).r == 204)
    Swag.require(image.pixelColor(23, 60).argb == Argb.White and image.pixelColor(102, 60).argb == Argb.White)

    let saved    = expect Document.decode((expect document.encode()).toSlice())
    let rendered = expect saved.editPage(0).render()
    Swag.require(Hash.Crc32.compute(rendered.pixels.toSlice()) == Hash.Crc32.compute(image.pixels.toSlice()))
}

// A radial gradient inside a luminosity mask contributes its varying coverage.
#test
{
    const Definition = """
        << /ShadingType 3 /ColorSpace /DeviceGray /BBox [10 10 90 90]
           /Coords [50 50 0 50 50 50] /Extend [true true]
           /Function << /FunctionType 2 /Domain [0 1] /N 1 /C0 [1] /C1 [0] >> >>
        """
    const Form       = "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency /I true /CS /DeviceGray >> /Resources << /Shading << /R 7 0 R >> >>"
    const Content    = "/M gs 0 g 0 0 100 100 re f"
    var extra: Array!{u8}
    addObject(ref extra, 5, "<< /Type /ExtGState /SMask << /S /Luminosity /BC [0] /G 6 0 R >> >>")
    addStreamObject(ref extra, 6, Form, cast([..] const u8, "/R sh"))
    addObject(ref extra, 7, Definition)
    let bytes    = singlePagePdf("/ExtGState << /M 5 0 R >>", cast([..] const u8, Content), extra.toSlice())
    let document = expect Document.decode(bytes.toSlice())
    let page     = document.editPage(0)
    Swag.require(page.items.count == 1 and page.items[0].hasMask)
    Swag.require(page.items[0].maskImage.width == 200 and page.items[0].maskImage.height == 200)
    let image = expect page.render()

    // PDFium gives 0, 51, 102, 127 and 255 at these points. The mask is sampled twice per point.
    let center = image.pixelColor(50, 50).r
    let near   = image.pixelColor(60, 50).r
    let mid    = image.pixelColor(70, 50).r
    let side   = image.pixelColor(75, 50).r
    let top    = image.pixelColor(50, 24).r
    Swag.require(center <= 5 and near >= 48 and near <= 56)
    Swag.require(mid >= 98 and mid <= 107 and side >= 123 and side <= 133)
    Swag.require(Math.abs(cast(s32, top) - cast(s32, side)) <= 4)
    Swag.require(image.pixelColor(92, 50).argb == Argb.White)
}

// A circular brush cannot represent non-concentric circles, a clipped radius, or an anisotropic CTM.
#test
{
    const Shifted  = "<< /ShadingType 3 /ColorSpace /DeviceGray /Coords [50 50 0 60 50 50] /Extend [true true] /Function << /FunctionType 2 /Domain [0 1] /N 1 >> >>"
    const Clipped  = "<< /ShadingType 3 /ColorSpace /DeviceGray /Coords [50 50 0 50 50 50] /Extend [true false] /Function << /FunctionType 2 /Domain [0 1] /N 1 >> >>"
    const Valid    = "<< /ShadingType 3 /ColorSpace /DeviceGray /Coords [50 50 0 50 50 50] /Extend [true true] /Function << /FunctionType 2 /Domain [0 1] /N 1 >> >>"
    const Reversed = "<< /ShadingType 3 /ColorSpace /DeviceGray /Coords [50 50 50 50 50 5] /Extend [true true] /Function << /FunctionType 2 /Domain [0 1] /N 1 >> >>"
    const Content  = "/Shifted sh /Clipped sh /Reversed sh q 2 0 0 1 0 0 cm /Valid sh Q"
    var extra: Array!{u8}
    addObject(ref extra, 5, Shifted)
    addObject(ref extra, 6, Clipped)
    addObject(ref extra, 7, Valid)
    addObject(ref extra, 8, Reversed)
    let bytes    = singlePagePdf("/Shading << /Shifted 5 0 R /Clipped 6 0 R /Valid 7 0 R /Reversed 8 0 R >>", cast([..] const u8, Content), extra.toSlice())
    let document = expect Document.decode(bytes.toSlice())
    Swag.require(not document.pages[0].items.count)
}
