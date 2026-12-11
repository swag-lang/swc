#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func dctDecodeDocument(width, height: s32, space, decode: string, jpeg: [..] const u8, mask: [..] const u8 = [], maskDecode = "")->Document
{
    var objects: Array!{u8}
    var definition = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /Device% /BitsPerComponent 8 /Filter /DCTDecode %", width, height, space, decode)
    if mask.count
    {
        definition += " /SMask 6 0 R"
        let maskDefinition = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode %", width, height, maskDecode)
        addStreamObject(ref objects, 6, maskDefinition.toString(), mask)
    }

    addStreamObject(ref objects, 5, definition.toString(), jpeg)
    return expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, "q 10 0 0 10 0 0 cm /Im0 Do Q"), objects.toSlice()).toSlice())
}

// A grayscale JPEG keeps one byte per sample when the PDF remaps its brightness.
#test
{
    let bytes          = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    let source         = expect Image.decode(".jpg", bytes.toSlice(), {keepJpegGrayscale: true})
    let inverted       = dctDecodeDocument(source.width, source.height, "Gray", "/Decode [1 0]", bytes.toSlice())
    let ranged         = dctDecodeDocument(source.width, source.height, "Gray", "/Decode [0.125 0.875]", bytes.toSlice())
    let identity       = dctDecodeDocument(source.width, source.height, "Gray", "/Decode [0 1]", bytes.toSlice())
    let inversePixels  = unwrap onlyItem(inverted.pages[0], .Image).imageValue()
    let rangePixels    = unwrap onlyItem(ranged.pages[0], .Image).imageValue()
    let identityPixels = unwrap onlyItem(identity.pages[0], .Image).imageValue()
    Swag.require(inversePixels.pixelFormat == .Gray8 and rangePixels.pixelFormat == .Gray8)
    Swag.require(Slice.equals(source.pixels.toSlice(), identityPixels.pixels.toSlice()))
    let stored   = expect inverted.encode()
    let reopened = expect Document.decode(stored.toSlice())
    let stream   = reopened.pages[0].items[0].image.encoded()
    Swag.require(stream.channels == 1 and stream.invertedSamples == 1)
    Swag.require(Slice.equals(stream.bytes.toSlice(), bytes.toSlice()))
    Swag.require(Slice.equals(reopened.pages[0].items[0].imageValue()!.pixels.toSlice(), inversePixels.pixels.toSlice()))
    for sample, i in source.pixels
    {
        Swag.require(inversePixels.pixels[i] == 255 - sample)
        Swag.require(rangePixels.pixels[i] == (259 + 6 * cast(u32, sample)) / 8)
    }
}

// DeviceRGB ranges apply in PDF channel order after the JPEG color transform.
#test
{
    const Width  = 19
    const Height = 3
    var samples: [Width * Height * 3] u8
    for i in Width * Height
    {
        samples[i * 3]     = cast(u8, 10 + i * 4)
        samples[i * 3 + 1] = cast(u8, 180 - i * 2)
        samples[i * 3 + 2] = cast(u8, 25 + i * 3)
    }

    let source        = Image.create(Width, Height, .RGB8, samples)
    let encoded       = expect source.encode(".jpg")
    let jpeg          = encoded.toArray()
    let plain         = expect Image.decode(".jpg", jpeg.toSlice())
    let inverted      = dctDecodeDocument(Width, Height, "RGB", "/Decode [1 0 1 0 1 0]", jpeg.toSlice())
    let ranged        = dctDecodeDocument(Width, Height, "RGB", "/Decode [1 0 0.25 0.75 0.125 0.625]", jpeg.toSlice())
    let inversePixels = unwrap onlyItem(inverted.pages[0], .Image).imageValue()
    let rangePixels   = unwrap onlyItem(ranged.pages[0], .Image).imageValue()
    for y in Height
    {
        for x in Width
        {
            let color = plain.pixelColor(x, y)
            Swag.require(inversePixels.pixelColor(x, y) == Color.fromRgb(255 - color.r, 255 - color.g, 255 - color.b))
            let green = cast(u8, (257 + 2 * cast(u32, color.g)) / 4)
            let blue  = cast(u8, (259 + 4 * cast(u32, color.b)) / 8)
            Swag.require(rangePixels.pixelColor(x, y) == Color.fromRgb(255 - color.r, green, blue))
        }
    }
}

// Color and alpha each apply their own /Decode before a JPEG soft mask is composed.
#test
{
    let bytes  = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    let source = expect Image.decode(".jpg", bytes.toSlice(), {keepJpegGrayscale: true})
    let masked = dctDecodeDocument(source.width, source.height, "Gray", "/Decode [0.125 0.875]", bytes.toSlice(), bytes.toSlice(), "/Decode [1 0]")
    let image  = unwrap onlyItem(masked.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGBA8 and image.width == source.width and image.height == source.height)
    for y in source.height
    {
        for x in source.width
        {
            let sample = source.pixelColor(x, y).r
            let value  = cast(u8, (259 + 6 * cast(u32, sample)) / 8)
            Swag.require(image.pixelColor(x, y) == Color.fromArgb(255 - sample, value, value, value))
        }
    }
}

// A lossless image samples the top and bottom rows of a differently sized JPEG mask.
#test
{
    const Width  = 7
    const Height = 5
    let bytes  = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    let source = expect Image.decode(".jpg", bytes.toSlice(), {keepJpegGrayscale: true})
    var samples: [Width * Height] u8
    for i in samples.count
    {
        samples[i] = cast(u8, i * 7)
    }

    var objects: Array!{u8}
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /Width 7 /Height 5 /ColorSpace /DeviceGray /BitsPerComponent 8 /SMask 6 0 R", samples)
    addStreamObject(ref objects, 6, "/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode", bytes.toSlice())
    let content  = cast([..] const u8, "q 7 0 0 5 0 0 cm /Im0 Do Q")
    let pdf      = singlePagePdf("/XObject << /Im0 5 0 R >>", content, objects.toSlice())
    let document = expect Document.decode(pdf.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for y in Height
    {
        for x in Width
        {
            let coverage = source.pixelColor(x * source.width / Width, y * source.height / Height).r
            let level    = samples[y * Width + x]
            Swag.require(image.pixelColor(x, y) == Color.fromArgb(coverage, level, level, level))
        }
    }
}

// JPEG color rows stay in place when a smaller JPEG mask supplies resampled coverage.
#test
{
    const Width  = 53
    const Height = 37
    var samples: [Width * Height * 3] u8
    for i in Width * Height
    {
        samples[i * 3]     = cast(u8, 24 + i % Width * 3)
        samples[i * 3 + 1] = cast(u8, 52 + i / Width * 5)
        samples[i * 3 + 2] = cast(u8, 166 - i / Width * 3)
    }

    let photo = Image.create(Width, Height, .RGB8, samples)
    let jpeg  = (expect photo.encode(".jpg")).toArray()
    let plain = expect Image.decode(".jpg", jpeg.toSlice())
    let alpha = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    let mask  = expect Image.decode(".jpg", alpha.toSlice(), {keepJpegGrayscale: true})

    let document = dctDecodeDocument(Width, Height, "RGB", "", jpeg.toSlice(), alpha.toSlice(), "/Decode [1 0]")
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for y in Height
    {
        for x in Width
        {
            let coverage = mask.pixelColor(x * mask.width / Width, y * mask.height / Height).r
            let color    = plain.pixelColor(x, y)
            Swag.require(image.pixelColor(x, y) == Color.fromArgb(255 - coverage, color.r, color.g, color.b))
        }
    }
}
