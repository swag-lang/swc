#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A soft mask applies after the source ink ranges and does not change the decoded colors.
#test
{
    const Width            = 11
    const Height           = 13
    const Properties       = "/Type /XObject /Subtype /Image /Width 11 /Height 13 /ColorSpace /DeviceCMYK /BitsPerComponent 8 /Filter /DCTDecode"
    const Coverage: [6] u8 = [0, 64, 255, 255, 128, 63]
    let jpeg = expect File.readAllBytes(guiTestFixturePath("cmyk-subsampled-11x13.jpg"))
    const Stencil: [2] u8 = [0xA0, 0x40]
    for hasDecode in [false, true]
    {
        var ranges: [4] Math.Vector2 = [{0, 1}, {0, 1}, {0, 1}, {0, 1}]
        if hasDecode
        {
            ranges = [{1, 0}, {0, 1}, {0.3, 0.7}, {1, 0}]
        }

        let mapped = expect Jpg.decodeCmyk(jpeg.toSlice(), ranges)
        let decode = hasDecode ? " /Decode [1 0 0 1 0.3 0.7 1 0]" : ""
        for stencil in [false, true]
        {
            var objects: Array!{u8}
            let mask       = stencil ? "Mask" : "SMask"
            let dictionary = Format.toString("% /% 6 0 R %", Properties, mask, decode)
            addStreamObject(ref objects, 5, dictionary.toString(), jpeg.toSlice())
            if stencil
            {
                addStreamObject(ref objects, 6, "/Type /XObject /Subtype /Image /Width 3 /Height 2 /ImageMask true /Decode [1 0]", Stencil)
            }
            else
            {
                addStreamObject(ref objects, 6, "/Type /XObject /Subtype /Image /Width 3 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8", Coverage)
            }

            const Content = "q 11 0 0 13 0 0 cm /Image Do Q"
            let bytes    = singlePagePdf("/XObject << /Image 5 0 R >>", cast([..] const u8, Content), objects.toSlice())
            let document = expect Document.decode(bytes.toSlice())
            let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
            for y in Height
            {
                for x in Width
                {
                    let color  = mapped.pixelColor(cast(s32, x), cast(s32, y))
                    let row    = y * 2 / Height
                    let column = x * 3 / Width
                    let set    = Stencil[row] >> (7 - column) & 1
                    let alpha  = stencil ? (set ? 255_u8 : 0_u8) : Coverage[row * 3 + column]
                    Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)) == Color.fromArgb(alpha, color.r, color.g, color.b))
                }
            }
        }
    }
}
