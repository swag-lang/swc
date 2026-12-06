#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A clipped path, text run and image keep their paint, including the state restored by Q.
#test
{
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /ExtGState /ca 0.502 /CA 0.251 /BM /Multiply >>")
    addObject(ref objects, 6, "<< /Type /ExtGState /ca 0.753 /BM /Screen >>")
    addStreamObject(ref objects, 7, "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8", [255_u8, 0, 0])
    let resources = "/ExtGState << /M 5 0 R /S 6 0 R >> /Font << /F << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> /XObject << /Im 7 0 R >>"
    let content   = """q 10 10 100 80 re W n
                     /M gs 1 0 0 rg 0 0 1 RG 20 20 40 30 re B
                     q /S gs 30 0 0 30 60 20 cm /Im Do Q
                     BT /F 18 Tf 1 0 0 1 20 70 Tm (Faded) Tj ET
                     Q 0 1 0 rg 90 30 60 40 re f"""
    let source    = expect Document.decode(singlePagePdf(resources, cast([..] const u8, content), objects.toSlice()).toSlice())
    let encoded   = expect source.encode()
    let decoded   = expect Document.decode(encoded.toSlice())
    let page      = ref decoded.pages[0]
    Swag.require(page.items.count == 4)
    Swag.require(page.items[0].kind == .Path and page.items[0].blend == .Multiply)
    Swag.require(page.items[0].itemFillColor() == Color.fromArgb(128, 255, 0, 0))
    Swag.require(page.items[0].itemStrokeColor() == Color.fromArgb(64, 0, 0, 255))
    Swag.require(page.items[1].kind == .Image and page.items[1].blend == .Screen)
    Swag.require(page.items[1].fillColor.a == 192)
    Swag.require(page.items[2].textValue() == "Faded" and page.items[2].blend == .Multiply)
    Swag.require(page.items[2].itemFillColor().a == 128)
    Swag.require(page.items[3].kind == .Path and page.items[3].blend == .Alpha)
    Swag.require(page.items[3].itemFillColor() == Color.fromRgb(0, 255, 0))
}
