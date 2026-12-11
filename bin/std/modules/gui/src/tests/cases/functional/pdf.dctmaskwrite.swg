#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A JPEG and its independently encoded soft mask survive saving with separate dictionaries.
#test
{
    const Width  = 53
    const Height = 37
    var colors: [Width * Height * 3] u8
    for i in Width * Height
    {
        colors[3 * i]     = cast(u8, 24 + i % Width * 3)
        colors[3 * i + 1] = cast(u8, 52 + i / Width * 5)
        colors[3 * i + 2] = cast(u8, 166 - i / Width * 3)
    }

    let photo = Image.create(Width, Height, .RGB8, colors)
    let jpeg  = (expect photo.encode(".jpg")).toArray()
    let alpha = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    const Mask = "/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode /Intent /RelativeColorimetric"
    var objects: Array!{u8}
    let forward = Format.toString("% /Decode [0 1] /Interpolate false", Mask)
    let inverse = Format.toString("% /Decode [1 0] /Interpolate true", Mask)
    let matte   = Format.toString("% /Matte [0 0 0]", Mask)
    addStreamObject(ref objects, 10, forward.toString(), alpha.toSlice())
    addStreamObject(ref objects, 11, inverse.toString(), alpha.toSlice())
    addStreamObject(ref objects, 12, matte.toString(), alpha.toSlice())

    var resources, content: String
    resources += "/XObject <<"
    for mask, index in [10_u32, 11, 11, 10, 12]
    {
        let properties = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Intent /RelativeColorimetric /SMask % 0 R /Decode [1 0 0 1 1 0] /Interpolate false", Width, Height, mask)
        addStreamObject(ref objects, 5 + cast(u32, index), properties.toString(), jpeg.toSlice())
        resources.appendFormat(" /Im% % 0 R", index, 5 + index)
        content.appendFormat("q % 0 0 % % 0 cm /Im% Do Q ", Width, Height, Width * index, index)
    }

    resources += " >>"
    let pdf    = singlePagePdf(resources.toString(), cast([..] const u8, content.toString()), objects.toSlice())
    let source = expect Document.decode(pdf.toSlice())
    Swag.require(not source.pages[0].items[4].image.encoded().bytes.count)
    let bytes    = expect source.encode()
    let reopened = expect Document.decode(bytes.toSlice())
    let items    = reopened.pages[0].items
    Swag.require(items.count == 5)
    Swag.require(items[0].imageValue() != items[1].imageValue())
    Swag.require(items[0].imageValue() == items[3].imageValue())
    Swag.require(items[1].imageValue() == items[2].imageValue())
    for item, i in items[0 until 4]
    {
        let encoded  = item.image.encoded()
        let mask     = unwrap encoded.softMask()
        let original = unwrap source.pages[0].items[i].imageValue()
        let inverted = i == 1 or i == 2
        Swag.require(Slice.equals(encoded.bytes.toSlice(), jpeg.toSlice()))
        Swag.require(encoded.invertedSamples == 5 and encoded.interpolatePresent and not encoded.interpolate)
        Swag.require(mask.imageIntent == "RelativeColorimetric")
        Swag.require(Slice.equals(mask.bytes.toSlice(), alpha.toSlice()))
        Swag.require(mask.width == 48 and mask.height == 32 and mask.intent == "RelativeColorimetric")
        Swag.require(mask.decodePresent and mask.inverted == inverted)
        Swag.require(mask.interpolatePresent and mask.interpolate == inverted)
        Swag.require(Slice.equals(item.imageValue()!.pixels.toSlice(), original.pixels.toSlice()))
    }
}

// Fractional device ranges remain on a retained JPEG with its soft mask and matte.
#test
{
    const Width  = 48
    const Height = 32
    var colors: [Width * Height * 3] u8
    for i in Width * Height
    {
        colors[3 * i]     = cast(u8, 24 + i % Width * 3)
        colors[3 * i + 1] = cast(u8, 52 + i / Width * 5)
        colors[3 * i + 2] = cast(u8, 166 - i / Width * 3)
    }

    let photo = Image.create(Width, Height, .RGB8, colors)
    let jpeg  = (expect photo.encode(".jpg")).toArray()
    let alpha = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    var objects: Array!{u8}
    const Mask = "/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode"
    let maskProperties = Format.toString("% /Width % /Height % /Matte [0.2 0.5 0.8]", Mask, Width, Height)
    addStreamObject(ref objects, 6, maskProperties.toString(), alpha.toSlice())

    const Base      = "/Type /XObject /Subtype /Image /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode"
    const Transform = "/DecodeParms << /ColorTransform 0 >>"
    const Ranges    = "/Decode [0.08 0.91 0.14 0.86 0.21 0.79]"
    let image = Format.toString("% /Width % /Height % % % /Interpolate false /SMask 6 0 R",
                                Base,
                                Width,
                                Height,
                                Transform,
                                Ranges)
    addStreamObject(ref objects, 5, image.toString(), jpeg.toSlice())

    let content       = cast([..] const u8, "q 48 0 0 32 0 0 cm /Image Do Q")
    let input         = singlePagePdf("/XObject << /Image 5 0 R >>", content, objects.toSlice())
    let source        = expect Document.decode(input.toSlice())
    let original      = source.pages[0].items[0]
    let sourceEncoded = original.image.encoded()
    Swag.require(sourceEncoded.filter == .Dct and sourceEncoded.jpegColorTransform == 0)
    Swag.require(Slice.equals(sourceEncoded.decodeBounds.toSlice(), [0.08, 0.91, 0.14, 0.86, 0.21, 0.79]))
    Swag.require(Slice.equals(sourceEncoded.bytes.toSlice(), jpeg.toSlice()))
    let pixels = unwrap original.imageValue()

    let saved    = expect source.encode()
    let reopened = expect Document.decode(saved.toSlice())
    let item     = reopened.pages[0].items[0]
    let encoded  = item.image.encoded()
    let mask     = unwrap encoded.softMask()
    Swag.require(encoded.filter == .Dct and encoded.channels == 3 and encoded.decodePresent)
    Swag.require(encoded.jpegColorTransform == 0 and encoded.interpolatePresent and not encoded.interpolate)
    Swag.require(Slice.equals(encoded.decodeBounds.toSlice(), [0.08, 0.91, 0.14, 0.86, 0.21, 0.79]))
    Swag.require(Slice.equals(encoded.bytes.toSlice(), jpeg.toSlice()))
    Swag.require(mask.width == Width and mask.height == Height)
    Swag.require(mask.matte.channels == 3 and Slice.equals(mask.matte.values, [0.2, 0.5, 0.8]))
    Swag.require(Slice.equals(mask.bytes.toSlice(), alpha.toSlice()))
    Swag.require(Slice.equals(item.imageValue()!.pixels.toSlice(), pixels.pixels.toSlice()))
}
