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

// A stitching function joins its linear pieces at the bounds, reads a backwards Encode from its far
// end, and keeps the hard step between pieces that do not meet.
#test
{
    const Definition = """
        << /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 200 0] /Extend [true true]
           /Function << /FunctionType 3 /Domain [0 1] /Bounds [0.5] /Encode [0 1 1 0]
                       /Functions [<< /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 1 >>
                                   << /FunctionType 2 /Domain [0 1] /C0 [0 0 1] /C1 [1 1 0] /N 1 >>] >> >>
        """
    let document = shadingDocument(Definition, "/A sh")
    let page     = document.editPage(0)
    Swag.require(page.items.count == 1 and page.items[0].hasAxialShading)
    let image = expect page.render()
    let start = image.pixelColor(1, 50)
    let first = image.pixelColor(50, 50)
    Swag.require(start.r > 245 and start.b < 10)
    Swag.require(first.r >= 123 and first.r <= 132 and first.g == 0 and first.b >= 123 and first.b <= 132)
    let before = image.pixelColor(98, 50)
    let after  = image.pixelColor(102, 50)
    Swag.require(before.b > 240 and before.r < 15 and after.r > 240 and after.g > 240 and after.b < 15)

    // The second piece runs from yellow back to blue.
    let second = image.pixelColor(150, 50)
    Swag.require(second.r >= 123 and
                 second.r <= 132 and
                 second.g >= 123 and
                 second.g <= 132 and
                 second.b >= 123 and
                 second.b <= 132)
    Swag.require(image.pixelColor(198, 50).b > 240)

    let saved    = expect Document.decode((expect document.encode()).toSlice())
    let rendered = expect saved.editPage(0).render()
    Swag.require(Hash.Crc32.compute(rendered.pixels.toSlice()) == Hash.Crc32.compute(image.pixels.toSlice()))
}

// A stitching function that leaves its domain, or whose bounds run backwards, paints nothing.
#test
{
    const Pieces = "/Functions [<< /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 1 >> << /FunctionType 2 /Domain [0 1] /C0 [0 0 1] /C1 [1 1 0] /N 1 >>]"
    var extra: Array!{u8}
    addObject(ref extra, 5, Format.toString("<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 200 0] /Domain [0 2] /Function << /FunctionType 3 /Domain [0 1] /Bounds [0.5] /Encode [0 1 0 1] % >> >>", Pieces).toString())
    addObject(ref extra, 6, Format.toString("<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 200 0] /Function << /FunctionType 3 /Domain [0 1] /Bounds [1.5] /Encode [0 1 0 1] % >> >>", Pieces).toString())
    let bytes    = singlePagePdf("/Shading << /A 5 0 R /B 6 0 R >>", cast([..] const u8, "/A sh /B sh"), extra.toSlice())
    let document = expect Document.decode(bytes.toSlice())
    Swag.require(document.pages[0].items.count == 0)
}

// A shading pattern selected by `scn` paints its shading through the filled path, under the
// pattern matrix rather than the current one, and its stitched colors survive a save.
#test
{
    const Resources = """
        /Pattern << /Axial 5 0 R /Moved 6 0 R >>
        """
    const Content   = """
        /Pattern cs /Axial scn 10 10 80 30 re f
        q 2 0 0 2 0 0 cm /Pattern cs /Moved scn 60 30 m 90 30 l 75 45 l f Q
        """
    const Function  = "/Function << /FunctionType 3 /Domain [0 1] /Bounds [0.5] /Encode [0 1 0 1] /Functions [<< /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 1 >> << /FunctionType 2 /Domain [0 1] /C0 [0 0 1] /C1 [0 1 0] /N 1 >>] >>"
    var extra: Array!{u8}
    addObject(ref extra, 5, Format.toString("<< /PatternType 2 /Shading << /ShadingType 2 /ColorSpace /DeviceRGB /Coords [10 0 90 0] % /Extend [true true] >> >>", Function).toString())
    addObject(ref extra, 6, Format.toString("<< /PatternType 2 /Matrix [1 0 0 1 100 0] /Shading << /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 0 100] % >> >>", Function).toString())
    let bytes    = singlePagePdf(Resources, cast([..] const u8, Content), extra.toSlice())
    let document = expect Document.decode(bytes.toSlice())
    let page     = document.editPage(0)
    Swag.require(page.items.count == 2 and page.items[0].hasAxialShading and page.items[1].hasAxialShading)
    let image = expect page.render()

    // The rectangle runs red to blue to green across its width and ends with its path.
    let left = image.pixelColor(12, 75)
    let mid  = image.pixelColor(50, 75)
    let end  = image.pixelColor(88, 75)
    Swag.require(left.r > 220 and left.g == 0 and left.b < 40)
    Swag.require(mid.b > 235 and mid.r < 20 and mid.g < 20)
    Swag.require(end.g > 200 and end.r < 40)
    Swag.require(image.pixelColor(50, 55).argb == Argb.White and image.pixelColor(95, 75).argb == Argb.White)

    // The cm doubles the triangle but not the pattern, whose gradient climbs the page: 70 points up
    // it is 0.4 of the way from blue to green. Nothing is painted outside the triangle.
    let tip = image.pixelColor(150, 30)
    Swag.require(tip.r < 10 and tip.g >= 95 and tip.g <= 110 and tip.b >= 145 and tip.b <= 160)
    Swag.require(image.pixelColor(150, 50).argb == Argb.White and image.pixelColor(121, 36).argb == Argb.White)

    let saved    = expect Document.decode((expect document.encode()).toSlice())
    let rendered = expect saved.editPage(0).render()
    Swag.require(Hash.Crc32.compute(rendered.pixels.toSlice()) == Hash.Crc32.compute(image.pixels.toSlice()))
}
