#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Re-encoding equal decoded pixels preserves each source interpolation declaration.
#test
{
    const Image  = "/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width 4 /Height 2 /BitsPerComponent 8"
    const Marks  = """
        q 16 0 0 8 0 0 cm /A Do Q
        q 16 0 0 8 16 0 cm /B Do Q
        q 16 0 0 8 32 0 cm /C Do Q
        q 16 0 0 8 48 0 cm /B Do Q
        """
    const Pixels = [64_u8, 193, 18, 213, 135, 32, 127, 72]
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Image, Pixels)
    addStreamObject(ref objects, 6, Format.toString("% /Interpolate false", Image).toString(), Pixels)
    addStreamObject(ref objects, 7, Format.toString("% /Interpolate true", Image).toString(), Pixels)

    let bytes  = singlePagePdf("/XObject << /A 5 0 R /B 6 0 R /C 7 0 R >>", cast([..] const u8, Marks), objects.toSlice())
    let source = expect Document.decode(bytes.toSlice())
    for item in source.pages[0].items
    {
        Swag.require(not item.image.encoded().bytes.count)
    }

    let encoded      = expect source.encode()
    let reopened     = expect Document.decode(encoded.toSlice())
    let encodedAgain = expect reopened.encode()
    let saved        = expect Document.decode(encodedAgain.toSlice())
    let items        = saved.pages[0].items.toSlice()
    Swag.require(items.count == 4)
    for item, index in items
    {
        let hint = item.image.encoded()
        Swag.require(hint.interpolatePresent == (index != 0))
        Swag.require(hint.interpolate == (index == 2))
        let original = unwrap source.pages[0].items[index].imageValue()
        Swag.require(Slice.equals(item.imageValue()!.pixels.toSlice(), original.pixels.toSlice()))
    }

    Swag.require(items[0].imageValue() != items[1].imageValue())
    Swag.require(items[1].imageValue() != items[2].imageValue())
    Swag.require(items[1].imageValue() == items[3].imageValue())
}
