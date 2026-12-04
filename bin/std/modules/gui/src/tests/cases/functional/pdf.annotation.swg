#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A direct normal Form appearance is fitted from its transformed BBox to Rect.
#test
{
    var objects: Array!{u8}
    addStreamObject(&objects, 5,
                    "/Type /XObject /Subtype /Form /BBox [10 20 30 40] /Matrix [2 0 0 1 5 -10] /Resources << >>",
                    cast(const [..] u8, "1 0 0 rg 10 20 20 20 re f"))
    addObject(&objects, 6, "<< /Type /Annot /Subtype /Square /Rect [60 40 100 80] /AP << /N 5 0 R >> >>")
    addObject(&objects, 7, "<< /Type /Annot /Subtype /Square /Rect [160 40 200 80] /F 34 /AP << /N 5 0 R >> >>")
    addStreamObject(&objects, 8,
                    "/Type /XObject /Subtype /Form /BBox [0 0 20 20] /Resources << >>",
                    cast(const [..] u8, "0 0 1 rg 0 0 20 20 re f"))
    addObject(&objects, 9, "<< /Type /Annot /Subtype /Widget /Rect [120 40 160 80] /AS /On /AP << /N 10 0 R >> >>")
    addObject(&objects, 10, "<< /Off 5 0 R /On 8 0 R >>")
    let input    = singlePagePdf("", cast(const [..] u8, "1 0 0 1 10 0 cm"), objects.toSlice(), "[0 0 200 100]", "/Annots [6 0 R 7 0 R 9 0 R]")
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
