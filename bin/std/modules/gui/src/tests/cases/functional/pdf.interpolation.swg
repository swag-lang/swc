#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// CPU magnification keeps declared smooth sampling and moderate scales bilinear.
#test
{
    const Image   = "/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width 4 /Height 4 /BitsPerComponent 8"
    const Pattern = [0_u8, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255]
    const Marks   = """
        q 12 0 0 12 0 0 cm /A Do Q
        q 12 0 0 12 12 0 cm /B Do Q
        q 12 0 0 12 24 0 cm /C Do Q
        q 8 0 0 8 36 0 cm /A Do Q
        q 8 0 0 8 44 0 cm /C Do Q
        """
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Image, Pattern)
    addStreamObject(ref objects, 6, Format.toString("% /Interpolate false", Image).toString(), Pattern)
    addStreamObject(ref objects, 7, Format.toString("% /Interpolate true", Image).toString(), Pattern)
    let bytes  = singlePagePdf("/XObject << /A 5 0 R /B 6 0 R /C 7 0 R >>", cast([..] const u8, Marks), objects.toSlice(), "[0 0 52 12]")
    let source = expect Document.decode(bytes.toSlice())
    var page   = source.pages[0]
    let pixels = expect page.render({scale: 1})
    Swag.require(pixels.pixelColor(2, 6).r == 0)
    Swag.require(pixels.pixelColor(14, 6).r == 0)
    Swag.require(pixels.pixelColor(26, 6).r == 84)
    Swag.require(pixels.pixelColor(37, 6).r == 63)
    Swag.require(pixels.pixelColor(37, 6) == pixels.pixelColor(45, 6))
}
