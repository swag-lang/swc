#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

// Equal Flate payloads with different Decode dictionaries describe distinct images.
#test
{
    const Width  = 64
    const Height = 32
    var colors: [Width * Height * 3] u8
    for y in Height
    {
        for x in Width
        {
            let at = (y * Width + x) * 3
            colors[at]     = cast(u8, 24 + x * 3)
            colors[at + 1] = cast(u8, 52 + y * 4)
            colors[at + 2] = cast(u8, 166 - y * 3)
        }
    }

    var zlib:    Compress.ZLib
    let compressed = expect zlib.compress(colors)
    var objects: Array!{u8}
    var resources, content: String
    resources += "/XObject <<"
    for variant, i in [0_u8, 1, 1, 0, 2, 2]
    {
        var properties: String = "/Type /XObject /Subtype /Image /Width 64 /Height 32 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Interpolate false"
        switch variant
        {
        case 1: properties += " /Decode [1 0 0 1 1 0]"
        case 2: properties += " /Decode [0 1 0 1 0 1]"
        }

        addStreamObject(&objects, 5 + cast(u32, i), properties.toString(), compressed.toSlice())
        resources.appendFormat(" /Im% % 0 R", i, 5 + i)
        content.appendFormat("q % 0 0 % % 0 cm /Im% Do Q ", Width, Height, Width * i, i)
    }

    resources += " >>"
    let input    = singlePagePdf(resources.toString(), cast(const [..] u8, content.toString()), objects.toSlice(), "[0 0 384 32]")
    let document = expect Document.decode(input.toSlice())
    let saved    = expect document.encode()
    let reopened = expect Document.decode(saved.toSlice())
    let items    = reopened.pages[0].items
    Swag.require(items.count == 6)
    Swag.require(items[0].imageValue() != items[1].imageValue() and items[0].imageValue() != items[4].imageValue())
    Swag.require(items[0].imageValue() == items[3].imageValue())
    Swag.require(items[1].imageValue() == items[2].imageValue())
    Swag.require(items[4].imageValue() == items[5].imageValue())
    for item, i in items
    {
        let encoded   = item.image.encoded()
        let hasDecode = i == 1 or i == 2 or i >= 4
        Swag.require(encoded.filter == .Flate and Slice.equals(encoded.bytes.toSlice(), compressed.toSlice()))
        Swag.require(encoded.decodePresent == hasDecode and
                     encoded.interpolatePresent == hasDecode and
                     not encoded.interpolate)
        Swag.require(encoded.invertedSamples == (i == 1 or i == 2 ? 5 : 0))
        Swag.require(Slice.equals(item.imageValue()!.pixels.toSlice(), document.pages[0].items[i].imageValue()!.pixels.toSlice()))
    }
}
