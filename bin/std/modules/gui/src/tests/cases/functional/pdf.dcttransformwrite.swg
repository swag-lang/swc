#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Equal JPEG data shares an object only when its explicit dictionary values agree.
#test
{
    let jpeg = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    const Dictionary = "/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode"
    let fields = ["/DecodeParms << /ColorTransform 0 >>",
                  "/DecodeParms << /ColorTransform 1 >>",
                  "",
                  "/DecodeParms << /ColorTransform 0 >> /Decode [0 1] /Interpolate false",
                  "/DecodeParms << /ColorTransform 0 >>"]
    var objects: Array!{u8}
    var content, resources: String
    resources += "/XObject <<"
    for field, index in fields
    {
        let properties = Format.toString("% %", Dictionary, field)
        addStreamObject(ref objects, 5 + cast(u32, index), properties.toString(), jpeg.toSlice())
        resources.appendFormat(" /Im% % 0 R", index, 5 + index)
        content.appendFormat("q 48 0 0 32 % 0 cm /Im% Do Q ", 48 * index, index)
    }

    resources += " >>"
    let pdf      = singlePagePdf(resources.toString(), cast([..] const u8, content.toString()), objects.toSlice())
    let source   = expect Document.decode(pdf.toSlice())
    let bytes    = expect source.encode()
    let reopened = expect Document.decode(bytes.toSlice())
    let items    = reopened.pages[0].items.toSlice()
    Swag.require(items.count == 5)
    Swag.require(items[0].imageValue() == items[4].imageValue())
    for item, i in items[0 until 4]
    {
        for prior in items[0 until i]
        {
            Swag.require(item.imageValue() != prior.imageValue())
        }
    }

    const Transforms: [5] s8 = [0, 1, -1, 0, 0]
    for item, i in items
    {
        let descriptor = item.image.encoded()
        let original   = unwrap source.pages[0].items[i].imageValue()
        Swag.require(Slice.equals(descriptor.bytes.toSlice(), jpeg.toSlice()))
        Swag.require(descriptor.jpegColorTransform == Transforms[i])
        Swag.require(descriptor.decodePresent == (i == 3))
        Swag.require(descriptor.interpolatePresent == (i == 3) and not descriptor.interpolate)
        Swag.require(Slice.equals(item.imageValue()!.pixels.toSlice(), original.pixels.toSlice()))
    }
}

// A keyed RGB JPEG keeps its raw bytes, decode directions, and explicit color transform.
#test
{
    const Width  = 32
    const Height = 16
    var colors: [Width * Height * 3] u8
    for i in Width * Height
    {
        colors[3 * i]     = cast(u8, 24 + i % Width * 3)
        colors[3 * i + 1] = cast(u8, 61 + i / Width * 4)
        colors[3 * i + 2] = cast(u8, 201 - i % Width * 2)
    }

    let photo = Image.create(Width, Height, .RGB8, colors)
    let jpeg  = (expect photo.encode(".jpg")).toArray()
    const Settings       = "/Filter /DCTDecode /Decode [1 0 0 1 1 0] /Mask [-10 100 25 300 110 255] /Interpolate true "
    const ColorTransform = "/DecodeParms << /ColorTransform 0 >>"
    let properties = Format.toString("% %", Settings, ColorTransform)
    let document   = dctParametersDocument(Width, Height, "RGB", properties.toString(), jpeg.toSlice())
    let pdf        = expect document.encode()
    let reopened   = expect Document.decode(pdf.toSlice())
    let item       = reopened.pages[0].items[0]
    let encoded    = item.image.encoded()
    Swag.require(encoded.jpegColorTransform == 0 and encoded.invertedSamples == 5 and encoded.interpolate)
    Swag.require(Slice.equals(encoded.colorKey.toSlice(), [-10_s64, 100, 25, 300, 110, 255]))
    Swag.require(Slice.equals(encoded.bytes.toSlice(), jpeg.toSlice()))
    Swag.require(Slice.equals(item.imageValue()!.pixels.toSlice(), document.pages[0].items[0].imageValue()!.pixels.toSlice()))

    const Extra = "/DecodeParms << /ColorTransform 0 /Extra 1 >>"
    let unsupported = Format.toString("% %", Settings, Extra)
    let other       = dctParametersDocument(Width, Height, "RGB", unsupported.toString(), jpeg.toSlice())
    Swag.require(not other.pages[0].items[0].image.encoded().bytes.count)
}
