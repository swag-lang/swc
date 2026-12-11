#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A page alias to DeviceGray uses the key, the decode range, and the JPEG stream on save.
#test
{
    let jpeg       = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    let plain      = expect Image.decode(".jpg", jpeg.toSlice(), {keepJpegGrayscale: true})
    let key        = plain.pixelColor(7, 7).r
    let dictionary = Format.toString("/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /Alias /BitsPerComponent 8 /Filter /DCTDecode /Decode [1 0] /Mask [% %]", key, key)
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, dictionary.toString(), jpeg.toSlice())
    let resources = "/XObject << /Im 5 0 R >> /ColorSpace << /Alias /GraySamples /GraySamples /DeviceGray >>"
    let content   = cast([..] const u8, "q 48 0 0 32 0 0 cm /Im Do Q")
    let bytes     = singlePagePdf(resources, content, objects.toSlice())
    let source    = expect Document.decode(bytes.toSlice())
    let item      = source.pages[0].items[0].image
    let image     = unwrap item.value()
    Swag.require(image.pixelFormat == .RGBA8)
    Swag.require(image.pixelColor(7, 7) == Color.fromArgb(0, 255 - key, 255 - key, 255 - key))
    Swag.require(Slice.equals(item.encoded().bytes.toSlice(), jpeg.toSlice()))

    let encoded   = expect source.encode()
    let saved     = expect Document.decode(encoded.toSlice())
    let rewritten = saved.pages[0].items[0].image
    Swag.require(rewritten.encoded().channels == 1 and rewritten.encoded().invertedSamples == 1)
    Swag.require(Slice.equals(rewritten.encoded().bytes.toSlice(), jpeg.toSlice()))
    Swag.require(Slice.equals(rewritten.value()!.pixels.toSlice(), image.pixels.toSlice()))
}

// Form resources own their alias resolution even when two forms share the same image object.
#test
{
    let gray      = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    let plainGray = expect Image.decode(".jpg", gray.toSlice(), {keepJpegGrayscale: true})
    var pixels: [32 * 16 * 3] u8
    for i in 32 * 16
    {
        pixels[i * 3]     = 24 + cast(u8, i % 32) * 3
        pixels[i * 3 + 1] = 78
        pixels[i * 3 + 2] = 160
    }

    let photo    = Image.create(32, 16, .RGB8, pixels)
    let rgb      = (expect photo.encode(".jpg")).toArray()
    let plainRgb = expect Image.decode(".jpg", rgb.toSlice())
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /Alias /BitsPerComponent 8 /Filter /DCTDecode /Decode [1 0]", gray.toSlice())
    addStreamObject(ref objects, 6, "/Type /XObject /Subtype /Image /Width 32 /Height 16 /ColorSpace /Alias /BitsPerComponent 8 /Filter /DCTDecode /Decode [1 0 1 0 1 0]", rgb.toSlice())
    let grayForm = cast([..] const u8, "q 48 0 0 32 0 0 cm /Im Do Q")
    let rgbForm  = cast([..] const u8, "q 32 0 0 16 0 0 cm /Im Do Q")
    addStreamObject(ref objects, 7, "/Type /XObject /Subtype /Form /BBox [0 0 48 32] /Resources << /XObject << /Im 5 0 R >> /ColorSpace << /Alias /DeviceGray >> >>", grayForm)
    addStreamObject(ref objects, 8, "/Type /XObject /Subtype /Form /BBox [0 0 48 32] /Resources << /XObject << /Im 5 0 R >> /ColorSpace << /Alias [/CalGray << /WhitePoint [0.9505 1 1.089] >>] >> >>", grayForm)
    addStreamObject(ref objects, 9, "/Type /XObject /Subtype /Form /BBox [0 0 32 16] /Resources << /XObject << /Im 6 0 R >> /ColorSpace << /Alias /DeviceRGB >> >>", rgbForm)
    let resources = "/XObject << /G 7 0 R /C 8 0 R /R 9 0 R >> /ColorSpace << /Alias /DeviceRGB >>"
    let content   = cast([..] const u8, "q 1 0 0 1 0 0 cm /G Do Q q 1 0 0 1 48 0 cm /C Do Q q 1 0 0 1 96 0 cm /R Do Q q 1 0 0 1 0 40 cm /G Do Q")
    let bytes     = singlePagePdf(resources, content, objects.toSlice())
    let document  = expect Document.decode(bytes.toSlice())
    let items     = document.pages[0].items
    Swag.require(items.count == 4)
    let first      = unwrap items[0].imageValue()
    let calibrated = unwrap items[1].imageValue()
    let third      = unwrap items[2].imageValue()
    let sample     = plainGray.pixelColor(7, 7).r
    Swag.require(first.pixelFormat == .Gray8 and first.pixelColor(7, 7).r == 255 - sample)
    Swag.require(calibrated.pixelColor(7, 7).r == sample)
    Swag.require(first != calibrated and first == items[3].imageValue())
    Swag.require(not items[1].image.encoded().bytes.count)
    let color = plainRgb.pixelColor(7, 7)
    Swag.require(third.pixelColor(7, 7) == Color.fromRgb(255 - color.r, 255 - color.g, 255 - color.b))
    Swag.require(Slice.equals(items[2].image.encoded().bytes.toSlice(), rgb.toSlice()))
}
