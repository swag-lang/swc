using Core, Pixel, Pdf

// A highlight without an appearance fills each of its quadrilaterals with its color, multiplied
// with the page. One without a color, or with an appearance, paints no band of its own.
#test
{
    var objects: Array!{u8}
    addObject(ref objects, 6, "<< /Type /Annot /Subtype /Highlight /Rect [20 20 100 60] /C [1 1 0] /QuadPoints [20 60 60 60 20 40 60 40 60 40 100 40 60 20 100 20] >>")
    addObject(ref objects, 7, "<< /Type /Annot /Subtype /Highlight /Rect [120 20 180 60] /QuadPoints [120 60 180 60 120 20 180 20] >>")
    let input    = singlePagePdf("", cast([..] const u8, "0 g 30 45 10 10 re f"), objects.toSlice(), "[0 0 200 100]", "/Annots [6 0 R 7 0 R]")
    let document = #move expect Document.decode(input.toSlice())
    let page     = document.editPage(0)
    Swag.require(page.items.count == 2)
    Swag.require(page.items[1].blend == .Multiply)

    let image = expect page.render()
    let band  = image.pixelColor(22, 45)
    Swag.require(band.r > 0.99 and band.g > 0.99 and band.b < 0.01)
    Swag.require(image.pixelColor(35, 50).argb == Argb.Black)
    Swag.require(image.pixelColor(80, 70).b < 0.01)
    Swag.require(image.pixelColor(80, 45).argb == Argb.White)
    Swag.require(image.pixelColor(150, 60).argb == Argb.White)
}

// Every annotation of a page is read, whatever their number.
#test
{
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Form /BBox [0 0 1 1] /Resources << >>", cast([..] const u8, "1 0 0 rg 0 0 1 1 re f"))
    var annotations: String = "/Annots ["
    for i in 300
    {
        let number = cast(u32, 6 + i)
        addObject(ref objects, number, Format.toString("<< /Type /Annot /Subtype /Stamp /Rect [% 40 % 41] /AP << /N 5 0 R >> >>", i % 150, i % 150 + 1).toString())
        annotations.appendFormat(" % 0 R", number)
    }

    annotations += "]"
    let input    = singlePagePdf("", [], objects.toSlice(), "[0 0 200 100]", annotations.toString())
    let document = #move expect Document.decode(input.toSlice())
    Swag.require(document.editPage(0).items.count == 300)
}
