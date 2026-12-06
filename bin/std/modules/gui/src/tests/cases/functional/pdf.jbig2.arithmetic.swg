#global if #command == Swag.CompilerCommand.Test

using Core, Core.Errors, Pixel, Pdf

private func templateImagePdf(samples: [..] const u8)->Array!{u8}
{
    const Dictionary = "/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width 23 /Height 23 /BitsPerComponent 1 /Filter /JBIG2Decode"
    var extra: Array!{u8}
    addStreamObject(ref extra, 5, Dictionary, samples)
    return singlePagePdf("/XObject << /Im 5 0 R >>", cast([..] const u8, "q 23 0 0 23 0 0 cm /Im Do Q"), extra.toSlice(), "[0 0 23 23]")
}

// The first arithmetic region from PDF.js bitmap-composite-or-xor-replace, in isolation.
#test
{
    const Encoded       = "AAAAADAAAQAAABMAAAAXAAAAFwAAAAAAAAAAAQAAAAAAAScAAQAAADYAAAAXAAAAFwAAAAAAAAAAAAAD//3/Av7+/nLGp27ufdFudh6GKMazwDz4b75jL/jivvd//6w="
    const Ink: [23] u32 = [0x7F00, 0x1FFC0, 0x7FFF0, 0xFFFF8, 0x1FFFFC, 0x1FFFFC, 0x3FFFFE, 0x3FFFFE, 0x7FFFFF, 0x7FFFFF, 0x7FFFFF, 0x7FFFFF, 0x7FFFFF, 0x7FFFFF, 0x7FFFFF, 0x3FFFFE, 0x3FFFFE, 0x1FFFFC, 0x1FFFFC, 0xFFFF8, 0x7FFF0, 0x1FFC0, 0x7F00]
    var samples  = expect Base64.decode(Encoded)
    let bytes    = templateImagePdf(samples.toSlice())
    let document = expect Document.decode(bytes.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for y in 23
    {
        for x in 23
        {
            let ink = (Ink[y] >> x) & 1
            Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)).r == (ink ? 0 : 255))
        }
    }

    // Each digit gives the composed black bit for a white or black region pixel.
    const Operators: [2][5] string = [["01", "00", "01", "10", "01"], ["11", "01", "10", "01", "01"]]
    for background in 2
    {
        samples[27] = background ? 68 : 64     // Allow the region operator to override the page operator.
        let pageOnly = expect decodeJbig2Bitmap(samples.toSlice()[until 30], 23, 23)
        Swag.require(pageOnly.count == 69)
        for sample in pageOnly
        {
            Swag.require(sample == (background ? 0x00 : 0xFF))
        }

        for rule, op in Operators[background]
        {
            samples[57] = cast(u8, op)
            let packed = expect decodeJbig2Bitmap(samples.toSlice(), 23, 23)
            Swag.require(packed.count == 69)
            for y in 23
            {
                for x in 23
                {
                    let source = (Ink[y] >> x) & 1
                    let bit    = (packed[y * 3 + x / 8] >> (7 - (x & 7))) & 1
                    Swag.require(bit == (rule[source] == '1' ? 0 : 1))
                }

                Swag.require((packed[y * 3 + 2] & 1) == (background ? 0 : 1))
            }
        }
    }

    samples[samples.count - 1] = 0
    let noTerminator = templateImagePdf(samples.toSlice())
    var error: Swag.Error
    discard catch Document.decode(noTerminator.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}
