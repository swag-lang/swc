#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func grayKeyedImage(source: const [..] u8, bits: u8, key: string)->Document
{
    var objects: Array!{u8}
    let dictionary = Format.toString("/Type /XObject /Subtype /Image /Width 11 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent % /Decode [1 0] /Mask [%]", bits, key)
    addStreamObject(&objects, 5, dictionary.toString(), source)
    const Content = "q 11 0 0 2 0 0 cm /Image Do Q"
    let pdf = singlePagePdf("/XObject << /Image 5 0 R >>", cast(const [..] u8, Content), objects.toSlice())
    return expect Document.decode(pdf.toSlice())
}

// The color key sees raw grayscale samples before the inverted Decode mapping.
#test
{
    const Samples: [22] u8 = [14, 108, 116, 117, 118, 166, 25, 117, 198, 185, 225, 233, 136, 105, 166, 178, 116, 253, 7, 108, 65, 184]
    let doc   = grayKeyedImage(Samples, 8, "116 117")
    let image = unwrap onlyItem(doc.pages[0], .Image).imageValue()
    for i in Samples.count
    {
        let coverage = Samples[i] >= 116 and Samples[i] <= 117 ? 0_u8 : 255_u8
        let level    = 255 - Samples[i]
        Swag.require(image.pixelColor(cast(s32, i % 11), cast(s32, i / 11)) == Color.fromArgb(coverage, level, level, level))
    }
}

// Packed grayscale samples preserve row padding and the inverted Decode mapping.
#test
{
    const Packed: [4] u8 = [0xA5, 0x7F, 0x91, 0x80]
    let doc   = grayKeyedImage(Packed, 1, "1 1")
    let image = unwrap onlyItem(doc.pages[0], .Image).imageValue()
    for y in 2
    {
        for x in 11
        {
            let set   = (Packed[y * 2 + x / 8] >> (7 - x % 8)) & 1
            let level = set ? 0_u8 : 255_u8
            Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)) == Color.fromArgb(level, level, level, level))
        }
    }
}
