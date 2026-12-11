#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Recover the straight device RGB values using the mask after its Decode mapping.
#test
{
    const Samples:  [12] u8 = [74, 100, 174, 30, 130, 220, 14, 28, 42, 255, 0, 230]
    const Coverage: [4] u8  = [127, 255, 0, 254]
    const Content = "q 2 0 0 2 0 0 cm /Image Do Q"
    var objects: Array!{u8}
    addStreamObject(ref objects, 6, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Matte [0.1 0.5 0.9] /Decode [1 0]", Coverage)
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask 6 0 R", Samples)
    let source   = singlePagePdf("/XObject << /Image 5 0 R >>", cast([..] const u8, Content), objects.toSlice())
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
    let jpeg    = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    let decoded = expect Image.decode(".jpg", jpeg.toSlice(), {keepJpegGrayscale: true})
    var coverage: [Width * Height] u8
    for i in coverage.count
    {
        coverage[i] = 128
    }

    var objects: Array!{u8}
    addStreamObject(ref objects, 6, "/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceGray /BitsPerComponent 8 /Matte [0.2]", coverage)
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode /SMask 6 0 R", jpeg.toSlice())
    let source   = singlePagePdf("/XObject << /Image 5 0 R >>", cast([..] const u8, Content), objects.toSlice())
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

// A source matte survives exact decimal serialization and remains part of image identity.
#test
{
    const Width  = 24
    const Height = 16
    var colors:   [Width * Height * 3] u8
    var coverage: [Width * Height] u8
    for y in Height
    {
        for x in Width
        {
            let at = y * Width + x
            colors[at * 3]     = 70
            colors[at * 3 + 1] = 100
            colors[at * 3 + 2] = cast(u8, 136 + x)
            coverage[at]       = cast(u8, 90 + y)
        }
    }

    var zlib: Compress.ZLib
    let primary = expect zlib.compress(colors)
    let alpha   = expect zlib.compress(coverage)
    const Mask = "/Type /XObject /Subtype /Image /Width 24 /Height 16 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode"
    var objects: Array!{u8}
    let first = Format.toString("% /Matte [0.0000000001 0.5000000000000001 0.9]", Mask)
    let next  = Format.toString("% /Matte [0.0000000001 0.5000000000000002 0.9]", Mask)
    addStreamObject(ref objects, 9, first.toString(), alpha.toSlice())
    addStreamObject(ref objects, 10, next.toString(), alpha.toSlice())

    var resources, content: String
    resources += "/XObject <<"
    for maskId, index in [9_u32, 10, 10, 9]
    {
        let properties = Format.toString("/Type /XObject /Subtype /Image /Width 24 /Height 16 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /SMask % 0 R", maskId)
        addStreamObject(ref objects, 5 + cast(u32, index), properties.toString(), primary.toSlice())
        resources.appendFormat(" /Im% % 0 R", index, 5 + index)
        content.appendFormat("q % 0 0 % % 0 cm /Im% Do Q ", Width, Height, Width * index, index)
    }

    resources += " >>"
    let input    = singlePagePdf(resources.toString(), cast([..] const u8, content.toString()), objects.toSlice())
    let document = expect Document.decode(input.toSlice())
    let saved    = expect document.encode()
    let decoded  = expect Document.decode(saved.toSlice())
    let items    = decoded.pages[0].items
    Swag.require(items.count == 4)
    Swag.require(items[0].imageValue() != items[1].imageValue())
    Swag.require(items[0].imageValue() == items[3].imageValue())
    Swag.require(items[1].imageValue() == items[2].imageValue())
    for item, i in items
    {
        let encoded  = item.image.encoded()
        let mask     = unwrap encoded.softMask()
        let original = unwrap document.pages[0].items[i].image.encoded().softMask()
        Swag.require(Slice.equals(encoded.bytes.toSlice(), primary.toSlice()))
        Swag.require(Slice.equals(mask.bytes.toSlice(), alpha.toSlice()))
        Swag.require(mask.matte.channels == 3 and Slice.equals(mask.matte.values, original.matte.values))
        Swag.require(mask.matte.values[0] == 0.0000000001 and mask.matte.values[1] > 0.5)
    }
}
