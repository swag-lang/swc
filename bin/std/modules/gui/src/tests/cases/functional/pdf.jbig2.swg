#global if #command == Swag.CompilerCommand.Test

using Core, Core.Errors, Pixel, Pdf

private func mmrImagePdf(samples: [..] const u8, decode = "[0 1]")->Array!{u8}
{
    var extra: Array!{u8}
    let dictionary = Format.toString("/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width 17 /Height 7 /BitsPerComponent 1 /Filter /JBIG2Decode /Decode %", decode)
    addStreamObject(ref extra, 5, dictionary.toString(), samples)
    return singlePagePdf("/XObject << /Im 5 0 R >>", cast([..] const u8, "q 17 0 0 7 0 0 cm /Im Do Q"), extra.toSlice(), "[0 0 17 7]")
}

// Three MMR regions cross byte boundaries and use OR, XOR, and replace composition.
#test
{
    const Encoded      = "AAAAADAAAQAAABMAAAARAAAABwAAAAAAAAAAQQAAAAAAAScAAQAAAB8AAAAIAAAABAAAAAMAAAABAAEmqI6BLYdwSxCgAgAgAAAAAicAAQAAAB0AAAAJAAAAAwAAAAcAAAADAgEmpglggTWIWACACAAAAAMnAAEAAAAaAAAABQAAAAIAAAALAAAABQQBI6CVJJQAQAQ="
    const Ink: [7] u32 = [0x0, 0x328, 0x418, 0x6C10, 0x9D70, 0x5780, 0xA800]
    let samples = expect Base64.decode(Encoded)
    for decode in ["[0 1]", "[1 0]"]
    {
        let bytes    = mmrImagePdf(samples.toSlice(), decode)
        let document = expect Document.decode(bytes.toSlice())
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        for y in 7
        {
            for x in 17
            {
                let white = (((Ink[y] >> x) & 1) == 0) == (decode == "[0 1]")
                Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)).r == (white ? 255 : 0))
            }
        }
    }

    var error: Swag.Error
    let truncated = mmrImagePdf(samples.toSlice()[until samples.count - 1])
    discard catch Document.decode(truncated.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}
