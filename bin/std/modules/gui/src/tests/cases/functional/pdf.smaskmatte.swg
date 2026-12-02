#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Recover the straight device RGB values using the mask after its Decode mapping.
#test
{
    const Samples:  [12] u8 = [74, 100, 174, 30, 130, 220, 14, 28, 42, 255, 0, 230]
    const Coverage: [4] u8  = [127, 255, 0, 254]
    const Content = "q 2 0 0 2 0 0 cm /Image Do Q"
    var objects: Array!{u8}
    addStreamObject(&objects, 6, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Matte [0.1 0.5 0.9] /Decode [1 0]", Coverage)
    addStreamObject(&objects, 5, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask 6 0 R", Samples)
    let source   = singlePagePdf("/XObject << /Image 5 0 R >>", cast(const [..] u8, Content), objects.toSlice())
    let document = expect Document.decode(source.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelColor(0, 0) == Color.fromArgb(128, 121, 73, 119))
    Swag.require(image.pixelColor(1, 0) == Color.fromArgb(0, 30, 130, 220))
    Swag.require(image.pixelColor(0, 1) == Color.fromRgb(14, 28, 42))
    Swag.require(image.pixelColor(1, 1) == Color.fromArgb(1, 255, 0, 230))
}

// A grayscale JPEG also uses the normalized mask to undo source preblending.
#test
{
    const Width   = 48
    const Height  = 32
    const Content = "q 48 0 0 32 0 0 cm /Image Do Q"
    let jpeg    = expect File.readAllBytes(guiTestDataPath("pdf-device-gray.jpg"))
    let decoded = expect Image.decode(".jpg", jpeg.toSlice(), {keepJpegGrayscale: true})
    var coverage: [Width * Height] u8
    for i in coverage.count
    {
        coverage[i] = 128
    }

    var objects: Array!{u8}
    addStreamObject(&objects, 6, "/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceGray /BitsPerComponent 8 /Matte [0.2]", coverage)
    addStreamObject(&objects, 5, "/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode /SMask 6 0 R", jpeg.toSlice())
    let source   = singlePagePdf("/XObject << /Image 5 0 R >>", cast(const [..] u8, Content), objects.toSlice())
    let document = expect Document.decode(source.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for y in Height
    {
        for x in Width
        {
            let expected = (cast(s32, decoded.pixelColor(cast(s32, x), cast(s32, y)).r) - 51) * 255 / 128 + 51
            let level    = cast(u8, Math.clamp(expected, 0, 255))
            Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)) == Color.fromArgb(128, level, level, level))
        }
    }
}
