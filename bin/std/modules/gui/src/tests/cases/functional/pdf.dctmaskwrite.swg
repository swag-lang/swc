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
    let alpha = expect File.readAllBytes(guiTestDataPath("pdf-device-gray.jpg"))
    const Mask = "/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode /Intent /RelativeColorimetric"
    var objects: Array!{u8}
    let forward = Format.toString("% /Decode [0 1] /Interpolate false", Mask)
    let inverse = Format.toString("% /Decode [1 0] /Interpolate true", Mask)
    let matte   = Format.toString("% /Matte [0 0 0]", Mask)
    addStreamObject(&objects, 10, forward.toString(), alpha.toSlice())
    addStreamObject(&objects, 11, inverse.toString(), alpha.toSlice())
    addStreamObject(&objects, 12, matte.toString(), alpha.toSlice())

    var resources, content: String
    resources += "/XObject <<"
    for mask, index in [10_u32, 11, 11, 10, 12]
    {
        let properties = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Intent /RelativeColorimetric /SMask % 0 R /Decode [1 0 0 1 1 0] /Interpolate false", Width, Height, mask)
        addStreamObject(&objects, 5 + cast(u32, index), properties.toString(), jpeg.toSlice())
        resources.appendFormat(" /Im% % 0 R", index, 5 + index)
        content.appendFormat("q % 0 0 % % 0 cm /Im% Do Q ", Width, Height, Width * index, index)
    }

    resources += " >>"
    let pdf    = singlePagePdf(resources.toString(), cast(const [..] u8, content.toString()), objects.toSlice())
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
        let mask     = unwrap encoded.jpegMask()
        let original = unwrap source.pages[0].items[i].imageValue()
        let inverted = i == 1 or i == 2
        Swag.require(Slice.equals(encoded.bytes.toSlice(), jpeg.toSlice()))
        Swag.require(encoded.invertedSamples == 5 and encoded.jpegInterpolatePresent and not encoded.interpolate)
        Swag.require(mask.imageIntent == "RelativeColorimetric")
        Swag.require(Slice.equals(mask.bytes.toSlice(), alpha.toSlice()))
        Swag.require(mask.width == 48 and mask.height == 32 and mask.intent == "RelativeColorimetric")
        Swag.require(mask.decodePresent and mask.inverted == inverted)
        Swag.require(mask.interpolatePresent and mask.interpolate == inverted)
        Swag.require(Slice.equals(item.imageValue()!.pixels.toSlice(), original.pixels.toSlice()))
    }
}
