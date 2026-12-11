#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Equal codestreams deduplicate when their exact decode bounds and interpolation agree.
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
    const Dictionary = "/Type /XObject /Subtype /Image /Width 32 /Height 16 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode"
    const First      = "/Decode [0.123456789012345 0.81 1 0 -0.125 1.125]"
    const Second     = "/Decode [0.123456789012346 0.81 1 0 -0.125 1.125]"
    const Nearest    = "/Decode [0.123456789012345 0.81 1 0 -0.125 1.125] /Interpolate false"
    let fields = [First, Second, Nearest, First, Second, Nearest,
                  "/Decode [0 0.8 1 0 0.1 0.9 1 0]",
                  "/Decode [0 0.8 1 0 0.1 0.9] /Intent /Perceptual",
                  "/Decode [0 0.8 1 0 0.1 0.9] /DecodeParms << /ColorTransform 1 >>",
                  "/Decode [0 0.8 1 0 0.1 /Missing]"]
    var objects: Array!{u8}
    var content, resources: String
    resources += "/XObject <<"
    for field, i in fields
    {
        let properties = Format.toString("% %", Dictionary, field)
        addStreamObject(ref objects, 5 + cast(u32, i), properties.toString(), jpeg.toSlice())
        resources.appendFormat(" /Im% % 0 R", i, 5 + i)
        content.appendFormat("q 32 0 0 16 % 0 cm /Im% Do Q ", Width * i, i)
    }

    resources += " >>"
    let pdf      = singlePagePdf(resources.toString(), cast([..] const u8, content.toString()), objects.toSlice())
    let source   = expect Document.decode(pdf.toSlice())
    let bytes    = expect source.encode()
    let reopened = expect Document.decode(bytes.toSlice())
    let items    = reopened.pages[0].items.toSlice()
    Swag.require(items.count == fields.count)
    for i in 3
    {
        for prior in items[0 until i]
        {
            Swag.require(items[i].imageValue() != prior.imageValue())
        }
    }

    for item, i in items[0 until 6]
    {
        let choice     = i % 3
        let firstBound = choice == 1 ? 0.123456789012346 : 0.123456789012345
        let encoded    = item.image.encoded()
        let original   = source.pages[0].items[i]
        Swag.require(item.imageValue() == items[choice].imageValue())
        Swag.require(encoded.filter == .Dct and encoded.channels == 3 and encoded.decodePresent)
        Swag.require(encoded.interpolatePresent == (choice == 2) and not encoded.interpolate)
        Swag.require(Slice.equals(encoded.decodeBounds.toSlice(), [firstBound, 0.81, 1.0, 0.0, -0.125, 1.125]))
        Swag.require(Slice.equals(encoded.decodeBounds.toSlice(), original.image.encoded().decodeBounds.toSlice()))
        Swag.require(Slice.equals(encoded.bytes.toSlice(), jpeg.toSlice()))
        Swag.require(Slice.equals(item.imageValue()!.pixels.toSlice(), original.imageValue()!.pixels.toSlice()))
    }

    for item in source.pages[0].items.toSlice()[6 until fields.count]
    {
        Swag.require(not item.image.encoded().bytes.count)
    }
}

#test
{
    let jpeg = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    const Dictionary = "/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode /Decode [0.14 0.875] /Interpolate true"
    const Paint      = "q 48 0 0 32 0 0 cm /Im Do Q"
    const Form       = "/Type /XObject /Subtype /Form /BBox [0 0 48 32] /Resources << /XObject << /Im 5 0 R >>"
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Dictionary, jpeg.toSlice())
    let plain     = Format.toString("% >>", Form)
    let alternate = Format.toString("% /ColorSpace << /DefaultGray [/CalGray << /WhitePoint [0.9505 1 1.089] /Gamma 1.2 >>] >> >>", Form)
    addStreamObject(ref objects, 6, plain.toString(), cast([..] const u8, Paint))
    addStreamObject(ref objects, 7, alternate.toString(), cast([..] const u8, Paint))

    const Resources = "/XObject << /Plain 6 0 R /Alternate 7 0 R >>"
    for order, i in ["/Plain Do /Alternate Do", "/Alternate Do /Plain Do"]
    {
        let pdf      = singlePagePdf(Resources, cast([..] const u8, order), objects.toSlice(), "[0 0 48 32]")
        let document = expect Document.decode(pdf.toSlice())
        let items    = document.pages[0].items
        Swag.require(items.count == 2)
        Swag.require(not items[1 - i].image.encoded().bytes.count)
        let encoded = items[i].image.encoded()
        Swag.require(encoded.filter == .Dct and encoded.channels == 1 and encoded.decodePresent)
        Swag.require(encoded.interpolatePresent and encoded.interpolate)
        Swag.require(Slice.equals(encoded.decodeBounds.toSlice(), [0.14, 0.875]))
        Swag.require(Slice.equals(encoded.bytes.toSlice(), jpeg.toSlice()))
        let saved    = expect document.encode()
        let reopened = expect Document.decode(saved.toSlice())
        let copy     = reopened.pages[0].items[i]
        Swag.require(Slice.equals(copy.image.encoded().decodeBounds.toSlice(), encoded.decodeBounds.toSlice()))
        Swag.require(Slice.equals(copy.image.encoded().bytes.toSlice(), jpeg.toSlice()))
        Swag.require(Slice.equals(copy.imageValue()!.pixels.toSlice(), items[i].imageValue()!.pixels.toSlice()))
    }
}

#test
{
    let jpeg     = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    let source   = dctParametersDocument(48, 32, "Gray", "/Filter /DCTDecode /Decode [-100000000000000000000.0 0.875]", jpeg.toSlice())
    let saved    = expect source.encode()
    let reopened = expect Document.decode(saved.toSlice())
    let copy     = reopened.pages[0].items[0].image.encoded()
    Swag.require(Slice.equals(copy.decodeBounds.toSlice(), [-100000000000000000000.0, 0.875]))
    Swag.require(Slice.equals(copy.bytes.toSlice(), jpeg.toSlice()))
}
