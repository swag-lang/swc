#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

// Distinct Decode dictionaries keep their JPEG bytes and independently encoded coverage.
#test
{
    const Width  = 11
    const Height = 13
    let jpeg = expect File.readAllBytes(guiTestFixturePath("cmyk-subsampled-11x13.jpg"))
    var coverage: [Width * Height] u8
    for i in coverage.count
    {
        coverage[i] = cast(u8, 24 + i / Width * 17)
    }

    var zlib: Compress.ZLib
    let alpha = expect zlib.compress(coverage)
    const Mask = "/Type /XObject /Subtype /Image /Width 11 /Height 13 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode"
    var objects: Array!{u8}
    addStreamObject(ref objects, 10, Mask, alpha.toSlice())
    let matte = Format.toString("% /Matte [0 0 0 0]", Mask)
    addStreamObject(ref objects, 11, matte.toString(), alpha.toSlice())

    var resources, content: String
    resources += "/XObject <<"
    for variant, i in [0_u8, 1, 1, 0, 2]
    {
        const Properties = "/Type /XObject /Subtype /Image /Width 11 /Height 13 /ColorSpace /DeviceCMYK /BitsPerComponent 8 /Filter /DCTDecode /Interpolate false"
        var properties = String.from(Properties)
        properties += variant == 1 ? " /Decode [1 0 0 1 1 0 1 0]" : " /Decode [0 1 0 1 0 1 0 1]"
        properties += variant == 2 ? " /SMask 11 0 R" : " /SMask 10 0 R"
        addStreamObject(ref objects, 5 + cast(u32, i), properties.toString(), jpeg.toSlice())
        resources.appendFormat(" /Im% % 0 R", i, 5 + i)
        content.appendFormat("q % 0 0 % % 0 cm /Im% Do Q ", Width, Height, Width * i, i)
    }

    resources += " >>"
    let bytes  = singlePagePdf(resources.toString(), cast([..] const u8, content.toString()), objects.toSlice())
    let source = expect Document.decode(bytes.toSlice())
    Swag.require(not source.pages[0].items[4].image.encoded().bytes.count)
    let saved    = expect source.encode()
    let reopened = expect Document.decode(saved.toSlice())
    let items    = reopened.pages[0].items
    Swag.require(items.count == 5)
    Swag.require(items[0].imageValue() != items[1].imageValue())
    Swag.require(items[0].imageValue() == items[3].imageValue())
    Swag.require(items[1].imageValue() == items[2].imageValue())
    for item, i in items[0 until 4]
    {
        let encoded = item.image.encoded()
        let mask    = unwrap encoded.softMask()
        Swag.require(encoded.filter == .Dct and encoded.channels == 4 and encoded.bits == 8)
        Swag.require(encoded.decodePresent and encoded.invertedSamples == (i == 1 or i == 2 ? 13 : 0))
        Swag.require(encoded.interpolatePresent and not encoded.interpolate)
        Swag.require(Slice.equals(encoded.bytes.toSlice(), jpeg.toSlice()))
        Swag.require(mask.filter == .Flate and mask.width == Width and mask.height == Height)
        Swag.require(Slice.equals(mask.bytes.toSlice(), alpha.toSlice()))
        Swag.require(Slice.equals(item.imageValue()!.pixels.toSlice(), source.pages[0].items[i].imageValue()!.pixels.toSlice()))
    }
}
