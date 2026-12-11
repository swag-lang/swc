#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A direct normal Form appearance is fitted from its transformed BBox to Rect.
#test
{
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Form /BBox [10 20 30 40] /Matrix [2 0 0 1 5 -10] /Resources << >>", cast([..] const u8, "1 0 0 rg 10 20 20 20 re f"))
    addObject(ref objects, 6, "<< /Type /Annot /Subtype /Square /Rect [60 40 100 80] /AP << /N 5 0 R >> >>")
    addObject(ref objects, 7, "<< /Type /Annot /Subtype /Square /Rect [160 40 200 80] /F 34 /AP << /N 5 0 R >> >>")
    addStreamObject(ref objects, 8, "/Type /XObject /Subtype /Form /BBox [0 0 20 20] /Resources << >>", cast([..] const u8, "0 0 1 rg 0 0 20 20 re f"))
    addObject(ref objects, 9, "<< /Type /Annot /Subtype /Widget /Rect [120 40 160 80] /AS /On /AP << /N 10 0 R >> >>")
    addObject(ref objects, 10, "<< /Off 5 0 R /On 8 0 R >>")
    let input    = singlePagePdf("", cast([..] const u8, "1 0 0 1 10 0 cm"), objects.toSlice(), "[0 0 200 100]", "/Annots [6 0 R 7 0 R 9 0 R]")
    let document = #move expect Document.decode(input.toSlice())
    let page     = document.editPage(0)
    Swag.require(page.items.count == 2)
    Swag.require(page.items[0].kind == .Path and page.items[1].kind == .Path)
    Swag.require(page.items[0].fillColor.r > 0.99 and page.items[0].fillColor.g < 0.01)
    Swag.require(page.items[1].fillColor.b > 0.99 and page.items[1].fillColor.r < 0.01)

    let image = expect page.render()
    Swag.require(image.pixelColor(70, 30).r > 0.9)
    Swag.require(image.pixelColor(50, 30).argb == Argb.White)
    Swag.require(image.pixelColor(130, 30).b > 0.9)
    Swag.require(image.pixelColor(170, 30).argb == Argb.White)
}

// A link can supply a solid RGB border without a normal appearance. Its stroke stays
// inside the cropped and rotated rectangle, with no effect on its local destination.
#test
{
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Form /BBox [0 0 20 20] /Resources << >>", cast([..] const u8, "0 0 1 rg 0 0 20 20 re f"))
    addObject(ref objects, 6, "<< /Type /Annot /Subtype /Link /Rect [30 40 60 60] /Border [0 0 2] /C [1 0 0] /Dest [3 0 R /Fit] >>")
    addObject(ref objects, 7, "<< /Type /Annot /Subtype /Link /Rect [30 70 60 90] /Border [0 0 0] /C [1 0 0] >>")
    addObject(ref objects, 8, "<< /Type /Annot /Subtype /Link /Rect [80 40 110 60] /Border [0 0 2] /C [1 0 0] /F 32 >>")
    addObject(ref objects, 9, "<< /Type /Annot /Subtype /Link /Rect [80 70 110 90] /Border [0 0 2] /C [1 0 0] /BS << /W 0 >> >>")
    addObject(ref objects, 10, "<< /Type /Annot /Subtype /Link /Rect [130 40 160 60] /Border [0 0 2] /C [1 0 0] /AP << /N 5 0 R >> >>")
    addObject(ref objects, 11, "<< /Type /Annot /Subtype /Link /Rect [130 70 160 90] /Border [0 0 2] /C [] >>")
    let source   = singlePagePdf("", [], objects.toSlice(), "[0 0 300 200]", "/CropBox [10 20 210 120] /Rotate 90 /Annots [6 0 R 7 0 R 8 0 R 9 0 R 10 0 R 11 0 R]")
    let document = #move expect Document.decode(source.toSlice())
    let page     = document.editPage(0)
    Swag.require(page.items.count == 2 and page.links.count == 6)
    let border = page.items[0]
    Swag.require(border.kind == .Path and border.hasStroke and not border.hasFill)
    Swag.require(border.strokeColor.argb == Argb.Red and border.strokeWidth == 2)
    Swag.require(border.path.controlBounds() == Math.Rectangle{21, 21, 18, 28})
    Swag.require(page.links[0].bounds == Math.Rectangle{20, 20, 20, 30})
    Swag.require(page.links[0].kind == .Page and page.links[0].pageIndex == 0)

    let image = expect page.render({scale: 2})
    Swag.require(image.pixelColor(42, 68).argb == Argb.Red)
    Swag.require(image.pixelColor(60, 68).argb == Argb.White)
    Swag.require(image.pixelColor(37, 68).argb == Argb.White)
    Swag.require(image.pixelColor(42, 158).argb == Argb.White)
    Swag.require(image.pixelColor(60, 270).argb == Argb.Blue)
}
