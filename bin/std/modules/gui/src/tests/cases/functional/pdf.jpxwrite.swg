#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Equal JPEG 2000 streams can describe different interpolation choices.
#test
{
    const Width  = 64
    const Height = 48
    var colors: [Width * Height * 3] u8
    for i in Width * Height
    {
        colors[i * 3]     = cast(u8, 18 + i % Width * 3)
        colors[i * 3 + 1] = cast(u8, 65 + i / Width * 3)
        colors[i * 3 + 2] = cast(u8, 190 - i / Width * 3)
    }

    let image      = Image.create(Width, Height, .RGB8, colors)
    let compressed = (expect image.encode(".jp2")).toArray()
    const Properties = "/Type /XObject /Subtype /Image /Width 64 /Height 48 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /JPXDecode"
    var objects: Array!{u8}
    var resources, content: String
    resources += "/XObject <<"
    for extra, i in ["", " /Interpolate false", " /Interpolate true", "", " /Interpolate false", " /Interpolate true", " /Decode [1 0 1 0 1 0]"]
    {
        let properties = Format.toString("% %", Properties, extra)
        addStreamObject(ref objects, 5 + cast(u32, i), properties.toString(), compressed.toSlice())
        resources.appendFormat(" /Im% % 0 R", i, 5 + i)
        content.appendFormat("q % 0 0 % % 0 cm /Im% Do Q ", Width, Height, Width * i, i)
    }

    resources += " >>"
    let bytes    = singlePagePdf(resources.toString(), cast([..] const u8, content.toString()), objects.toSlice(), "[0 0 448 48]")
    let document = expect Document.decode(bytes.toSlice())
    Swag.require(not document.pages[0].items[6].image.encoded().bytes.count)

    let saved    = expect document.encode()
    let reopened = expect Document.decode(saved.toSlice())
    let items    = reopened.pages[0].items
    Swag.require(items.count == 7)
    Swag.require(items[0].imageValue() != items[1].imageValue())
    Swag.require(items[1].imageValue() != items[2].imageValue())
    for item, i in items[0 until 6]
    {
        let encoded = item.image.encoded()
        let choice  = i % 3
        Swag.require(item.imageValue() == items[choice].imageValue())
        Swag.require(encoded.filter == .Jpx and encoded.channels == 3 and encoded.bits == 8)
        Swag.require(encoded.interpolatePresent == (choice != 0) and encoded.interpolate == (choice == 2))
        Swag.require(Slice.equals(encoded.bytes.toSlice(), compressed.toSlice()))
        Swag.require(Slice.equals(item.imageValue()!.pixels.toSlice(), document.pages[0].items[i].imageValue()!.pixels.toSlice()))
    }
}
