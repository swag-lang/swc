#global if #command == Swag.CompilerCommand.Test

using Core, Core.Errors, Pixel, Pdf

private func templateImagePdf(samples: const [..] u8)->Array!{u8}
{
    const Dictionary = "/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width 23 /Height 23 /BitsPerComponent 1 /Filter /JBIG2Decode"
    var extra: Array!{u8}
    addStreamObject(&extra, 5, Dictionary, samples)
    return singlePagePdf("/XObject << /Im 5 0 R >>", cast(const [..] u8, "q 23 0 0 23 0 0 cm /Im Do Q"), extra.toSlice(), "[0 0 23 23]")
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

    samples[samples.count - 1] = 0
    let noTerminator = templateImagePdf(samples.toSlice())
    var error: Swag.Error
    discard catch Document.decode(noTerminator.toSlice()) as error
    Swag.require(error.value() is InvalidFormatError)
}
