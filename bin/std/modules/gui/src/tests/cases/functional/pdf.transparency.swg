#global if #command == Swag.CompilerCommand.Test

using Core, Core.Math, Pixel, Pdf

// Builds a one-page document over a 200 by 100 page and returns it.
private func transparencyDocument(resources, content: string, extra: [..] const u8)->Document => expect Document.decode(singlePagePdf(resources, cast([..] const u8, content), extra).toSlice())

// A luminosity mask whose group paints white over the lower-left quarter of a 100 by 100 box.
//
// White is full luminosity and therefore full coverage; everywhere else the group paints
// nothing and the black backdrop leaves the coverage at zero. Object 5 is the graphics state
// that selects it and object 6 is the group.
private func luminosityMaskObjects()->Array!{u8}
{
    var result: #returntype
    addObject(ref result, 5, "<< /Type /ExtGState /SMask << /S /Luminosity /G 6 0 R >> >>")
    addStreamObject(ref result, 6, "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency /CS /DeviceGray >>", cast([..] const u8, "1 g 0 0 50 50 re f"))
    return result
}

// Counts the pixels of a frame the mark's own colour reaches at full coverage.
//
// The mark is painted a saturated red no part of the surrounding window uses, so the count is
// the mark's area on screen and nothing else.
private func markedPixels(frame: *const Image)->u64
{
    var result: #returntype
    for y in frame.height
    {
        for x in frame.width
        {
            let color = frame.pixelColor(x, y)
            if color.r > 200 and color.g < 60 and color.b < 60
            {
                result += 1
            }
        }
    }

    return result
}

// A text-only decode reads the text a soft mask covers without building the mask, and reads it
// exactly as the complete decode indexes it.
#test
{
    let fileName = Testing.tempFilePath("gui-pdf-masked-text-", ".pdf")
    defer discard catch File.delete(fileName)
    let objects = luminosityMaskObjects()
    let content = "/GS0 gs BT /F0 24 Tf 10 40 Td (Masked words) Tj ET 1 0 0 rg 0 0 50 50 re f"
    let bytes   = singlePagePdf("/ExtGState << /GS0 5 0 R >> /Font << /F0 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >>", cast([..] const u8, content), objects.toSlice())
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var reader = expect Reader.open(fileName.toString())
    var page   = expect reader.loadPage(0)
    Swag.require(page.items.count == 2)
    let index = TextIndex.build(ref page)
    Swag.require(index.text == "Masked words")
    Swag.require((expect reader.loadPageText(0)) == index.text)
}

// Translated image placements share the samples only when their mask sampling agrees.
#test
{
    var objects = #move luminosityMaskObjects()
    let source  = [220_u8, 10, 20, 220, 10, 20, 220, 10, 20, 220, 10, 20]
    addStreamObject(ref objects, 7, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8", source)
    let resources = "/ExtGState << /M 5 0 R >> /XObject << /Im 7 0 R >>"
    let content   = """q /M gs 100 0 0 100 0 0 cm /Im Do Q
                     q 1 0 0 1 100 0 cm /M gs 100 0 0 100 0 0 cm /Im Do Q
                     q /M gs -100 0 0 100 100 0 cm /Im Do Q"""
    let document  = transparencyDocument(resources, content, objects.toSlice())
    let page      = ref document.pages[0]
    Swag.require(page.items.count == 3)
    let first      = unwrap page.items[0].imageValue()
    let translated = unwrap page.items[1].imageValue()
    let reflected  = unwrap page.items[2].imageValue()
    Swag.require(first == translated)
    Swag.require(first != reflected)
    Swag.require(first.pixelColor(0, 1).a == 255 and first.pixelColor(1, 1).a == 0)
    Swag.require(reflected.pixelColor(0, 1).a == 0 and reflected.pixelColor(1, 1).a == 255)
}

// Constant alpha modulates the fill and the stroke independently.
#test
{
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /ExtGState /ca 0.25 /CA 0.5 >>")

    let document = transparencyDocument("/ExtGState << /GS0 5 0 R >>", "/GS0 gs 1 0 0 rg 0 0 1 RG 0 0 50 50 re B", objects.toSlice())
    let item     = onlyItem(document.pages[0], .Path)
    Swag.require(item.itemFillColor() == Color.fromArgb(64, 255, 0, 0))
    Swag.require(item.itemStrokeColor() == Color.fromArgb(128, 0, 0, 255))
}

// `/BM` selects a blend mode by name, from an array of alternatives, and never by a name this
// module cannot express.
#test
{
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /ExtGState /BM /Multiply >>")
    addObject(ref objects, 6, "<< /Type /ExtGState /BM [/Fictional /Screen /Darken] >>")
    addObject(ref objects, 7, "<< /Type /ExtGState /BM /Fictional >>")

    let resources = "/ExtGState << /GS0 5 0 R /GS1 6 0 R /GS2 7 0 R >>"
    let content   = "/GS0 gs 0 0 5 5 re f /GS1 gs 0 0 5 5 re f /GS2 gs 0 0 5 5 re f"
    let document  = transparencyDocument(resources, content, objects.toSlice())
    let page      = ref document.pages[0]
    Swag.require(page.items.count == 3)
    Swag.require(page.items[0].blend == .Multiply)
    Swag.require(page.items[1].blend == .Screen)

    // An unknown name leaves the mode in force rather than resetting the page to normal.
    Swag.require(page.items[2].blend == .Screen)
}

// A luminosity soft mask becomes the coverage a filled path is painted through.
#test
{
    let objects  = luminosityMaskObjects()
    let document = transparencyDocument("/ExtGState << /GS0 5 0 R >>", "/GS0 gs 0 g 0 0 100 100 re f", objects.toSlice())
    let item     = onlyItem(document.pages[0], .Path)
    Swag.require(item.hasMask)

    // The coverage covers exactly the mark's own page-space box, so it is anchored there rather
    // than stretched over whatever shape samples it.
    Swag.require(item.maskRect == {0, 0, 100, 100})
    Swag.require(item.maskImage.width == 200 and item.maskImage.height == 200)

    // The group's white quarter is the lower left in PDF coordinates, which a page states from
    // its top-left corner: covered below and to the left, clear above and to the right.
    Swag.require(item.maskImage.pixelColor(20, 180).a == 255)
    Swag.require(item.maskImage.pixelColor(20, 20).a == 0)
    Swag.require(item.maskImage.pixelColor(180, 180).a == 0)
    Swag.require(item.maskImage.pixelColor(180, 20).a == 0)
}

// Luminosity weights the red, green, and blue channels in the mask group's color space.
#test
{
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /ExtGState /SMask << /S /Luminosity /G 6 0 R >> >>")
    let colors = "1 0 0 rg 0 0 31 30 re f 0 1 0 rg 31 0 30 30 re f 0 0 1 rg 61 0 30 30 re f"
    addStreamObject(ref objects, 6, "/Type /XObject /Subtype /Form /BBox [0 0 91 30] /Group << /S /Transparency /CS /DeviceRGB >>", cast([..] const u8, colors))

    let document = transparencyDocument("/ExtGState << /M 5 0 R >>", "/M gs 0 g 0 0 91 30 re f", objects.toSlice())
    let item     = onlyItem(document.pages[0], .Path)
    Swag.require(item.hasMask)
    Swag.require(item.maskImage.pixelColor(30, 30).a == 76)
    Swag.require(item.maskImage.pixelColor(90, 30).a == 150)
    Swag.require(item.maskImage.pixelColor(150, 30).a == 27)
}

// An image takes its coverage in its own alpha channel rather than through a second texture.
#test
{
    var objects         = #move luminosityMaskObjects()
    let samples: [4] u8 = [255, 255, 255, 255]
    addStreamObject(ref objects, 7, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8", samples)

    let resources = "/ExtGState << /GS0 5 0 R >> /XObject << /Im0 7 0 R >>"
    let document  = transparencyDocument(resources, "/GS0 gs q 100 0 0 100 0 0 cm /Im0 Do Q", objects.toSlice())
    let item      = onlyItem(document.pages[0], .Image)
    Swag.require(not item.hasMask)

    let image = unwrap item.imageValue()
    Swag.require(image.pixelFormat == .RGBA8)
    Swag.require(image.pixelColor(0, 1) == Color.fromArgb(255, 255, 255, 255))
    Swag.require(image.pixelColor(1, 0).a == 0)
}

// A graphics state inside a transparency group cannot clear the mask the group is behind.
//
// The mask applies to what the group composites, not to the marks inside it, and the writers
// that produce drop shadows always reset the mask inside the group before filling. Applying it
// per mark instead leaves the shadow as an opaque block over the illustration it sits behind.
#test
{
    var objects = #move luminosityMaskObjects()
    addObject(ref objects, 7, "<< /Type /ExtGState /SMask /None /ca 0.5 >>")
    addStreamObject(ref objects, 8, "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency >>", cast([..] const u8, "/GS1 gs 0 g 0 0 100 100 re f"))

    let resources = "/ExtGState << /GS0 5 0 R /GS1 7 0 R >> /XObject << /Fm0 8 0 R >>"
    let document  = transparencyDocument(resources, "/GS0 gs /Fm0 Do", objects.toSlice())
    let item      = onlyItem(document.pages[0], .Path)
    Swag.require(item.hasMask)
    Swag.require(item.maskImage.pixelColor(20, 180).a == 255)
    Swag.require(item.maskImage.pixelColor(180, 20).a == 0)

    // The group's own constant alpha still applies to the marks it contains.
    Swag.require(item.itemFillColor().a == 128)
}

// A group's own transparency multiplies the one in force around it.
#test
{
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /ExtGState /ca 0.5 >>")
    addObject(ref objects, 6, "<< /Type /ExtGState /ca 0.5 >>")
    addStreamObject(ref objects, 7, "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency >>", cast([..] const u8, "/GS1 gs 0 0 100 100 re f"))

    let resources = "/ExtGState << /GS0 5 0 R /GS1 6 0 R >> /XObject << /Fm0 7 0 R >>"
    let document  = transparencyDocument(resources, "/GS0 gs /Fm0 Do", objects.toSlice())
    Swag.require(onlyItem(document.pages[0], .Path).itemFillColor().a == 64)
}

// `/SMask /None` clears a mask that was in force.
#test
{
    var objects = #move luminosityMaskObjects()
    addObject(ref objects, 7, "<< /Type /ExtGState /SMask /None >>")

    let resources = "/ExtGState << /GS0 5 0 R /GS1 7 0 R >>"
    let document  = transparencyDocument(resources, "/GS0 gs /GS1 gs 0 0 100 100 re f", objects.toSlice())
    Swag.require(not onlyItem(document.pages[0], .Path).hasMask)
}

// A mask stays registered with the marks it covers whatever transform the view paints under.
//
// The coverage is anchored to the page rectangle it was rasterized over, and the view maps page
// points to the surface itself. Anchoring it in surface coordinates instead would hold the mask
// still while the marks under it moved and grew with the zoom, so the same page painted at two
// scales would show two different shapes.
#test
{
    let objects  = luminosityMaskObjects()
    let fileName = Testing.tempFilePath("gui-pdf-softmask-", ".pdf")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, singlePagePdf("/ExtGState << /GS0 5 0 R >>", cast([..] const u8, "/GS0 gs 1 0 0 rg 0 0 100 100 re f"), objects.toSlice()).toSlice())

    var host: Testing.HeadlessHost
    host.setup(640, 450)

    let view = PdfView.create(ref host.root)
    expect view.open(fileName.toString())
    view.resize(600, 400)
    view.applyLayout()

    // The mask keeps a fifty-point square of the hundred-point mark, so the mark covers 2500
    // pixels at one pixel per point and four times that at two.
    view.setZoom(1)
    settlePdfView(ref host, view)
    let singleFrame = host.render()
    view.setZoom(2)
    settlePdfView(ref host, view)
    let doubledFrame = host.render()
    Swag.require(not view.reportedPaintError)
    Swag.require(Math.isEqualEpsilon(cast(f32, markedPixels(ref singleFrame)), 2500.0, 400.0))
    Swag.require(Math.isEqualEpsilon(cast(f32, markedPixels(ref doubledFrame)), 10_000.0, 1_000.0))
}

// A form with no transparency group passes the mask down to the marks it holds, and a mask
// nested inside another multiplies with it.
#test
{
    var objects = #move luminosityMaskObjects()
    addStreamObject(ref objects, 7, "/Type /XObject /Subtype /Form /BBox [0 0 100 100]", cast([..] const u8, "0 0 100 100 re f"))

    let resources = "/ExtGState << /GS0 5 0 R >> /XObject << /Fm0 7 0 R >>"
    let document  = transparencyDocument(resources, "/GS0 gs /Fm0 Do", objects.toSlice())
    let item      = onlyItem(document.pages[0], .Path)
    Swag.require(item.hasMask)
    Swag.require(item.maskImage.pixelColor(20, 180).a == 255)
    Swag.require(item.maskImage.pixelColor(180, 20).a == 0)
}

// Image soft masks sample one coverage field in page space, including mirrored and rotated draws.
#test
{
    var coverage = Pixel.Image.create(5, 2, .RGBA8)
    for index in coverage.pixels.count / 4
    {
        let bytes = coverage.pixels.storage() + index * 4
        bytes[0], bytes[1], bytes[2] = 255
        bytes[3] = cast(u8, index * 27)
    }

    var source = Pixel.Image.create(7, 3, .RGBA8)
    for index in source.pixels.count / 4
    {
        let bytes = source.pixels.storage() + index * 4
        bytes[0] = 51
        bytes[1] = 99
        bytes[2] = 201
        bytes[3] = cast(u8, 127 + index * 5)
    }

    const Region = Math.Rectangle{2, 3, 8, 6}
    const Transforms: [3] Math.Transform2 = [{9, 0, 0, 6, 1, 3},
                                             {-9, 0, 0, -6, 11, 9},
                                             {7, 2, -3, 6, 3, 2}]
    for transform in Transforms
    {
        var item: Pdf.Item
        var copied = source
        item.image     = #move ImageReference.create(#move copied)
        item.transform = transform
        maskImagePixels(ref item, ref coverage, Region)
        for y in source.height
        {
            let v = (cast(f32, y) + 0.5) / cast(f32, source.height)
            for x in source.width
            {
                let u     = (cast(f32, x) + 0.5) / cast(f32, source.width)
                let point = transform.transformPoint({u, v})
                let maskX = cast(s32, ((point.x - Region.x) / Region.width * coverage.width))
                let maskY = cast(s32, ((point.y - Region.y) / Region.height * coverage.height))
                let color = source.pixelColor(x, y)
                let alpha = cast(u8, (cast(u32, color.a) * coverage.pixelColor(maskX, maskY).a) / 255)
                Swag.require(item.image.value()!.pixelColor(x, y) == color.withAlpha(alpha))
            }
        }
    }
}

// Translated placements share one mask without sharing different coverage modes.
#test
{
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /ExtGState /SMask << /S /Alpha /G 7 0 R >> >>")
    addObject(ref objects, 6, "<< /Type /ExtGState /SMask << /S /Luminosity /G 7 0 R /BC [0 0 0] >> >>")
    addStreamObject(ref objects, 7, "/Type /XObject /Subtype /Form /BBox [0 0 10 10] /Group << /S /Transparency /CS /DeviceRGB >>", cast([..] const u8, "0 0 5 10 re f"))
    addStreamObject(ref objects, 8, "/Type /XObject /Subtype /Image /Width 2 /Height 1 /BitsPerComponent 8 /ColorSpace /DeviceRGB", [255_u8, 0, 0, 0, 255, 0])

    const Resources = "/ExtGState << /A 5 0 R /L 6 0 R >> /XObject << /Im 8 0 R >>"
    const Marks     = """
        q /A gs 10 0 0 10 0 0 cm /Im Do Q
        q 1 0 0 1 12 4 cm /A gs 10 0 0 10 0 0 cm /Im Do Q
        q /L gs 10 0 0 10 0 0 cm /Im Do Q
        """
    let document = transparencyDocument(Resources, Marks, objects.toSlice())
    let page     = ref document.pages[0]
    Swag.require(page.items.count == 3)
    for placed in 2
    {
        let image = unwrap page.items[placed].imageValue()
        Swag.require(image.pixelColor(0, 0).a == 255)
        Swag.require(image.pixelColor(1, 0).a == 0)
    }

    let luminosity = unwrap page.items[2].imageValue()
    Swag.require(luminosity.pixelColor(0, 0).a == 0)
    Swag.require(luminosity.pixelColor(1, 0).a == 0)
}
