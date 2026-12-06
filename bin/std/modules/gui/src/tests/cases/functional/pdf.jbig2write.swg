#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A small arithmetic-coded gray page with a single generic region.
private const Jbig2Samples = "AAAAADAAAQAAABMAAAAXAAAAFwAAAAAAAAAAAQAAAAAAAScAAQAAADYAAAAXAAAAFwAAAAAAAAAAAAAD//3/Av7+/nLGp27ufdFudh6GKMazwDz4b75jL/jivvd//6w="
private const Jbig2Image   = "/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width 23 /Height 23 /BitsPerComponent 1 /Filter /JBIG2Decode"

#test
{
    let samples = expect Base64.decode(Jbig2Samples)
    var objects: Array!{u8}
    var resources, content: String
    resources += "/XObject <<"
    for extra, i in ["", " /Decode [1 0]", " /Interpolate false", "", " /Decode [1 0]", " /Interpolate false", " /DecodeParms << >>"]
    {
        let dictionary = Format.toString("% %", Jbig2Image, extra)
        addStreamObject(ref objects, 5 + cast(u32, i), dictionary.toString(), samples.toSlice())
        resources.appendFormat(" /Im% % 0 R", i, 5 + i)
        content.appendFormat("q 23 0 0 23 % 0 cm /Im% Do Q ", 23 * i, i)
    }

    resources += " >>"
    let bytes    = singlePagePdf(resources.toString(), cast([..] const u8, content.toString()), objects.toSlice(), "[0 0 161 23]")
    let document = expect Document.decode(bytes.toSlice())
    Swag.require(not document.pages[0].items[6].image.encoded().bytes.count)
    let saved    = expect document.encode()
    let reopened = expect Document.decode(saved.toSlice())
    let items    = reopened.pages[0].items
    Swag.require(items.count == 7)
    Swag.require(items[0].imageValue() != items[1].imageValue() and items[0].imageValue() != items[2].imageValue())
    for item, i in items[0 until 6]
    {
        let encoded = item.image.encoded()
        let choice  = i % 3
        Swag.require(item.imageValue() == items[choice].imageValue())
        Swag.require(encoded.filter == .Jbig2 and encoded.channels == 1 and encoded.bits == 1)
        Swag.require(encoded.decodePresent == (choice == 1) and encoded.invertedSamples == (choice == 1 ? 1 : 0))
        Swag.require(encoded.interpolatePresent == (choice == 2) and not encoded.interpolate)
        Swag.require(Slice.equals(encoded.bytes.toSlice(), samples.toSlice()))
        Swag.require(Slice.equals(item.imageValue()!.pixels.toSlice(), document.pages[0].items[i].imageValue()!.pixels.toSlice()))
    }
}

#test
{
    let samples = expect Base64.decode(Jbig2Samples)
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Jbig2Image, samples.toSlice())
    const Body = "q 23 0 0 23 0 0 cm /Im Do Q"
    const Form = "/Type /XObject /Subtype /Form /BBox [0 0 23 23] /Resources << /XObject << /Im 5 0 R >>"
    let plain     = Format.toString("% >>", Form)
    let alternate = Format.toString("% /ColorSpace << /DefaultGray [/CalGray << /WhitePoint [0.9505 1 1.089] /Gamma 1.2 >>] >> >>", Form)
    addStreamObject(ref objects, 6, plain.toString(), cast([..] const u8, Body))
    addStreamObject(ref objects, 7, alternate.toString(), cast([..] const u8, Body))

    const Resources = "/XObject << /Plain 6 0 R /Alternate 7 0 R >>"
    for order, i in ["/Plain Do /Alternate Do", "/Alternate Do /Plain Do"]
    {
        let bytes    = singlePagePdf(Resources, cast([..] const u8, order), objects.toSlice(), "[0 0 23 23]")
        let document = expect Document.decode(bytes.toSlice())
        let items    = document.pages[0].items
        Swag.require(items.count == 2)
        Swag.require(items[i].image.encoded().filter == .Jbig2)
        Swag.require(Slice.equals(items[i].image.encoded().bytes.toSlice(), samples.toSlice()))
        Swag.require(not items[1 - i].image.encoded().bytes.count)
    }
}
