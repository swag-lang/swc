#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func dctParametersDocument(width, height: s32, space, filters: string, samples: const [..] u8)->Document
{
    var objects: Array!{u8}
    let dictionary = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /Device% /BitsPerComponent 8 %", width, height, space, filters)
    addStreamObject(&objects, 5, dictionary.toString(), samples)
    let content = cast(const [..] u8, "q 10 0 0 10 0 0 cm /Im Do Q")
    let pdf     = singlePagePdf("/XObject << /Im 5 0 R >>", content, objects.toSlice())
    return expect Document.decode(pdf.toSlice())
}

// The terminal filter reads ColorTransform before applying its RGB key and decode ranges.
#test
{
    const Width  = 19
    const Height = 11
    var photo = Image.create(Width, Height, .RGB8)
    photo.fill(Color.fromRgb(255, 0, 0))
    let encoded = expect photo.encode(".jpg", Jpg.EncodeOptions{quality: 100})
    let jpeg    = encoded.toArray()
    let normal  = expect Image.decode(".jpg", jpeg.toSlice())
    let rawDoc  = dctParametersDocument(Width, Height, "RGB", "/Filter /DCTDecode /DecodeParms << /ColorTransform 0 >>", jpeg.toSlice())
    let raw     = unwrap onlyItem(rawDoc.pages[0], .Image).imageValue()
    let sample  = raw.pixelColor(4, 5)
    Swag.require(sample.r >= 74 and sample.r <= 78 and sample.g >= 83 and sample.g <= 87 and sample.b >= 252)
    Swag.require(sample != normal.pixelColor(4, 5))
    Swag.require(not rawDoc.pages[0].items[0].image.encoded().bytes.count)

    var zlib: Compress.ZLib
    let packed = expect zlib.compress(jpeg.toSlice())
    const Raw = "/Filter [/FlateDecode /DCTDecode] /DecodeParms [null << /ColorTransform 0 >>] /Mask [-10 118 70 255 180 300] /Decode [1 0 0 1 1 0]"
    let wrappedDoc = dctParametersDocument(Width, Height, "RGB", Raw, packed.toSlice())
    let wrapped    = unwrap onlyItem(wrappedDoc.pages[0], .Image).imageValue()
    Swag.require(wrapped.pixelFormat == .RGBA8)
    Swag.require(wrapped.pixelColor(4, 5) == Color.fromArgb(0, 255 - sample.r, sample.g, 255 - sample.b))
    Swag.require(not wrappedDoc.pages[0].items[0].image.encoded().bytes.count)

    const Converted = "/Filter [/FlateDecode /DCTDecode] /DecodeParms [<< /ColorTransform 0 >> << /ColorTransform 1 >>] /Decode [1 0 0 1 1 0]"
    let convertedDoc = dctParametersDocument(Width, Height, "RGB", Converted, packed.toSlice())
    let converted    = unwrap onlyItem(convertedDoc.pages[0], .Image).imageValue()
    let ordinary     = normal.pixelColor(4, 5)
    Swag.require(converted.pixelColor(4, 5) == Color.fromRgb(255 - ordinary.r, ordinary.g, 255 - ordinary.b))
}

// Adobe APP14 takes precedence when it follows the JPEG frame marker.
#test
{
    const Width  = 19
    const Height = 11
    var photo = Image.create(Width, Height, .RGB8)
    photo.fill(Color.fromRgb(24, 97, 203))
    let encoded    = expect photo.encode(".jpg")
    let jpeg       = encoded.toArray()
    let normal     = expect Image.decode(".jpg", jpeg.toSlice())
    var beforeScan = 0_u64
    for i in jpeg.count - 1
    {
        if jpeg[i] == 0xFF and jpeg[i + 1] == 0xDA
        {
            beforeScan = i
            break
        }
    }

    Swag.require(beforeScan > 2)
    const AdobeYcbcr: [16] u8 = [0xFF, 0xEE, 0, 14, 'A', 'd', 'o', 'b', 'e', 0, 100, 0, 0, 0, 0, 1]
    var marked: Array!{u8}
    marked.add(jpeg.toSlice()[until beforeScan])
    marked.add(AdobeYcbcr)
    marked.add(jpeg.toSlice()[beforeScan to])
    let document = dctParametersDocument(Width, Height, "RGB", "/Filter /DCTDecode /DecodeParms << /ColorTransform 0 >>", marked.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(Slice.equals(image.pixels.toSlice(), normal.pixels.toSlice()))
}

// A grayscale JPEG still interprets its PDF decode range with a ColorTransform parameter.
#test
{
    let jpeg   = expect File.readAllBytes(guiTestDataPath("pdf-device-gray.jpg"))
    let source = expect Image.decode(".jpg", jpeg.toSlice(), {keepJpegGrayscale: true})
    let pdf    = dctParametersDocument(source.width, source.height, "Gray", "/Filter /DCTDecode /DecodeParms << /ColorTransform 0 >> /Decode [1 0]", jpeg.toSlice())
    let image  = unwrap onlyItem(pdf.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .Gray8)
    for i in source.byteCount
    {
        Swag.require(image.pixels[i] == 255 - source.pixels[i])
    }
}
