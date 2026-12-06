#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

// Reuse both compressed streams without combining two distinct mask dictionaries.
#test
{
    const Width      = 56
    const Height     = 40
    const MaskWidth  = 28
    const MaskHeight = 16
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

    var coverage: [(MaskWidth + 1) * MaskHeight] u8
    for y in MaskHeight
    {
        let at = y * (MaskWidth + 1)
        coverage[at]     = 1
        coverage[at + 1] = cast(u8, 36 + y * 5)
        for x in MaskWidth - 1
        {
            coverage[at + x + 2] = 4
        }
    }

    var zlib: Compress.ZLib
    let primary = expect zlib.compress(colors)
    let alpha   = expect zlib.compress(coverage)
    const Mask = "/Type /XObject /Subtype /Image /Width 28 /Height 16 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode /DecodeParms << /Predictor 15 /Columns 28 >> /Intent /RelativeColorimetric"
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
        let properties = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Intent /Perceptual /SMask % 0 R /Interpolate false", Width, Height, mask)
        addStreamObject(ref objects, 5 + cast(u32, index), properties.toString(), primary.toSlice())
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
        let inverted = i == 1 or i == 2
        Swag.require(encoded.filter == .Flate and encoded.interpolatePresent and not encoded.interpolate)
        Swag.require(Slice.equals(encoded.bytes.toSlice(), primary.toSlice()))
        Swag.require(mask.filter == .Flate and mask.predictor == 15)
        Swag.require(mask.width == MaskWidth and mask.height == MaskHeight)
        Swag.require(mask.intent == "RelativeColorimetric" and mask.imageIntent == "Perceptual")
        Swag.require(Slice.equals(mask.bytes.toSlice(), alpha.toSlice()))
        Swag.require(mask.decodePresent and mask.inverted == inverted)
        Swag.require(mask.interpolatePresent and mask.interpolate == inverted)
        Swag.require(Slice.equals(item.imageValue()!.pixels.toSlice(), source.pages[0].items[i].imageValue()!.pixels.toSlice()))
    }
}
