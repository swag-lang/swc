#global if #command == Swag.CompilerCommand.Test

using Core, Core.Math, Pixel, Pdf

private func shadingDocument(definition, content: string)->Document
{
    var extra: Array!{u8}
    addObject(ref extra, 5, definition)
    let bytes = singlePagePdf("/Shading << /A 5 0 R >>", cast([..] const u8, content), extra.toSlice())
    return expect Document.decode(bytes.toSlice())
}

// A non-extended axial gradient and its bounding box intersect the active path clip.
#test
{
    const Definition = "<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [40 0 160 0] /BBox [35 20 155 80] /Function << /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 1 >> >>"
    let document = shadingDocument(Definition, "q 20 25 m 170 25 l 170 75 l h W n /A sh Q")
    let page     = document.editPage(0)
    Swag.require(page.items.count == 1 and
                 page.items[0].hasAxialShading and
                 page.items[0].clipPath != InvalidClipPath)
    let image   = expect page.render()
    let middle  = image.pixelColor(100, 65)
    let nearEnd = image.pixelColor(145, 65)
    Swag.require(middle.r >= 123 and middle.r <= 130 and middle.g == 0 and middle.b >= 126 and middle.b <= 132)
    Swag.require(nearEnd.b > 215 and nearEnd.r < 40)
    Swag.require(image.pixelColor(35, 65).argb == Argb.White and image.pixelColor(156, 65).argb == Argb.White)
    Swag.require(image.pixelColor(50, 50).argb == Argb.White and image.pixelColor(100, 10).argb == Argb.White)

    let saved    = expect Document.decode((expect document.encode()).toSlice())
    let rendered = expect saved.editPage(0).render()
    Swag.require(Hash.Crc32.compute(rendered.pixels.toSlice()) == Hash.Crc32.compute(image.pixels.toSlice()))
    page.setItemFillColor(0, Color.fromArgb(Argb.Green))
    let edited = expect page.render()
    Swag.require(edited.pixelColor(100, 65).argb == Argb.Green)
    discard expect document.encode()
}

// DeviceCMYK crosses all eight clamp boundaries and retains its color space when saved.
#test
{
    const Definition = """
        << /ShadingType 2 /ColorSpace /DeviceCMYK /Coords [0 0 200 0] /Extend [true true]
           /Function << /FunctionType 2 /Domain [0 1]
                       /Range [0.2 0.69 0.15 0.8 0.25 0.55 0.3 0.75]
                       /C0 [0.05 0 0.1 0.1] /C1 [0.85 0.95 0.6 0.9] /N 1 >> >>
        """
    let document = shadingDocument(Definition, "/A sh")
    let page     = document.editPage(0)
    Swag.require(page.items.count == 1 and page.items[0].hasAxialShading)
    let image = expect page.render()
    Swag.require(image.pixelColor(0, 50).r >= 126 and
                 image.pixelColor(0, 50).r <= 130 and
                 image.pixelColor(0, 50).g >= 138 and
                 image.pixelColor(0, 50).g <= 142 and
                 image.pixelColor(0, 50).b >= 113 and
                 image.pixelColor(0, 50).b <= 117)
    let mid = image.pixelColor(100, 50)
    Swag.require(mid.r >= 8 and mid.r <= 14 and mid.g >= 2 and mid.g <= 8 and mid.b >= 34 and mid.b <= 41)
    let blueCrossover = image.pixelColor(115, 50)
    Swag.require(blueCrossover.r == 0 and
                 blueCrossover.g == 0 and
                 blueCrossover.b >= 11 and
                 blueCrossover.b <= 15)
    Swag.require(image.pixelColor(130, 50).argb == Argb.Black)
    let end = image.pixelColor(199, 50)
    Swag.require(end.r == 0 and end.g == 0 and end.b == 0)

    let saved         = expect document.encode()
    let savedDocument = expect Document.decode(saved.toSlice())
    let rendered      = expect savedDocument.editPage(0).render()
    Swag.require(Hash.Crc32.compute(rendered.pixels.toSlice()) == Hash.Crc32.compute(image.pixels.toSlice()))
}

// Shearing changes the isolines as well as the transformed endpoints.
#test
{
    const Definition = "<< /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 80 0] /Extend [true true] /Function << /FunctionType 2 /Domain [0 1] /N 1 >> >>"
    let document = shadingDocument(Definition, "q 1 0 .5 1 20 0 cm /A sh Q")
    let image    = expect document.editPage(0).render()
    let middle   = image.pixelColor(100, 50)
    Swag.require(middle.r >= 171 and middle.r <= 180 and middle.r == middle.g and middle.r == middle.b)
    Swag.require(image.pixelColor(5, 50).argb == Argb.Black and image.pixelColor(195, 50).argb == Argb.White)
}

// Function-domain and range clamps create plateaus, and Extend applies only on the chosen side.
#test
{
    const Definition = "<< /ShadingType 2 /ColorSpace /DeviceGray /Coords [50 0 150 0] /Domain [.1 .9] /Extend [true false] /Function << /FunctionType 2 /Domain [.25 .75] /Range [.35 .55] /N 1 >> >>"
    let document = shadingDocument(Definition, "/A sh")
    let image    = expect document.editPage(0).render()
    let first    = image.pixelColor(5, 50)
    let middle   = image.pixelColor(100, 50)
    let last     = image.pixelColor(145, 50)
    Swag.require(first.r == 89 and middle.r >= 126 and middle.r <= 131 and last.r == 140)
    Swag.require(image.pixelColor(170, 50).argb == Argb.White)
}

// A rectangular PDF clip remains active when the saved shading is evaluated from its original definition.
#test
{
    const Definition = "<< /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 200 0] /Extend [true true] /Function << /FunctionType 2 /Domain [0 1] /N 1 >> >>"
    let document = shadingDocument(Definition, "q 25 20 125 60 re W n /A sh Q")
    let image    = expect document.editPage(0).render()
    let saved    = expect Document.decode((expect document.encode()).toSlice())
    let rendered = expect saved.editPage(0).render()
    Swag.require(Hash.Crc32.compute(rendered.pixels.toSlice()) == Hash.Crc32.compute(image.pixels.toSlice()))
    Swag.require(rendered.pixelColor(20, 50).argb == Argb.White and rendered.pixelColor(160, 50).argb == Argb.White)
}

// A moved shading keeps its original support and transforms the gradient with it.
#test
{
    const Definition = "<< /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 200 0] /Extend [true true] /Function << /FunctionType 2 /Domain [0 1] /N 1 >> >>"
    let document = shadingDocument(Definition, "/A sh")
    let page     = document.editPage(0)
    page.setItemTransform(0, Transform2.createTranslation(10, 12))
    let image    = expect page.render()
    let saved    = expect Document.decode((expect document.encode()).toSlice())
    let rendered = expect saved.editPage(0).render()
    Swag.require(rendered.pixelColor(40, 4).argb == Argb.White and rendered.pixelColor(4, 30).argb == Argb.White)
    Swag.require(rendered.pixelColor(40, 30) == image.pixelColor(40, 30) and rendered.pixelColor(150, 60) == image.pixelColor(150, 60))
    Swag.require(rendered.pixelColor(40, 30).r < 50 and rendered.pixelColor(150, 60).r > 170)
}

// A repeated Form resolves the shading name in its own resources on every placement.
#test
{
    const Definition = "<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 70 0] /Extend [true true] /Function << /FunctionType 2 /N 1 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] >> >>"
    const Form       = "/Type /XObject /Subtype /Form /BBox [0 0 75 55] /Resources << /Shading << /A 6 0 R >> >>"
    const Resources  = "/XObject << /F 5 0 R /Bad 7 0 R >> /Shading << /A << /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 70 0] /Function << /FunctionType 2 /N 1 /Domain [0 1] >> >> >>"
    const Content    = "/Bad Do /Bad Do q 1 0 0 1 10 5 cm /F Do Q q 1 0 0 1 100 8 cm /F Do Q"
    var extra: Array!{u8}
    addStreamObject(ref extra, 5, Form, cast([..] const u8, "/A sh"))
    addObject(ref extra, 6, Definition)
    addStreamObject(ref extra, 7, "/Type /XObject /Subtype /Form /BBox [0 0 200 100]", cast([..] const u8, "0 sh"))

    let bytes    = singlePagePdf(Resources, cast([..] const u8, Content), extra.toSlice())
    let document = expect Document.decode(bytes.toSlice())
    let page     = document.editPage(0)
    Swag.require(page.items.count == 2 and page.axialShadings.count == 2)
    let image = expect page.render()
    let left  = image.pixelColor(15, 65)
    let right = image.pixelColor(105, 65)
    Swag.require(left.r > 225 and left.g == 0 and left.b < 30)
    Swag.require(left == right and image.pixelColor(90, 65).argb == Argb.White)

    let saved    = expect Document.decode((expect document.encode()).toSlice())
    let rendered = expect saved.editPage(0).render()
    Swag.require(Hash.Crc32.compute(rendered.pixels.toSlice()) == Hash.Crc32.compute(image.pixels.toSlice()))
}
