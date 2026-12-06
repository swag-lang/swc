#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Byte expansion preserves fractional levels, odd row lengths, and raw color keys.
#test
{
    const Width  = 11_u64
    const Height = 2_u64
    for bits in [1_u64, 2, 4]
    {
        let rowBytes = (Width * bits + 7) / 8
        let maximum  = (1_u64 << bits) - 1
        var packed: [12] u8
        for y in Height
        {
            for x in Width
            {
                let sample = (13 * x + 7 * y + 2) & maximum
                let bit    = bits * x
                packed[y * rowBytes + bit / 8] |= cast(u8, sample << (8 - bits - bit % 8))
            }
        }

        for extra, i in ["/Decode [0.12 0.87]", "/Decode [1.12 -0.01] /Mask [0 0]"]
        {
            var objects: Array!{u8}
            let dictionary = Format.toString("/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width 11 /Height 2 /BitsPerComponent % %", bits, extra)
            addStreamObject(ref objects, 5, dictionary.toString(), packed[0 until Height * rowBytes])
            const Content = "q 11 0 0 2 0 0 cm /Image Do Q"
            let bytes    = singlePagePdf("/XObject << /Image 5 0 R >>", cast([..] const u8, Content), objects.toSlice())
            let document = expect Document.decode(bytes.toSlice())
            let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
            let low      = i ? 1.12_f32 : 0.12_f32
            let high     = i ? -0.01_f32 : 0.87_f32
            for y in Height
            {
                for x in Width
                {
                    let sample = (13 * x + 7 * y + 2) & maximum
                    let value  = low + cast(f32, sample) * (high - low) / cast(f32, maximum)
                    let level  = cast(u8, Math.clamp(Math.round(value * 255.0), 0, 255))
                    let alpha  = i and sample == 0 ? 0_u8 : 255_u8
                    Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)) == Color.fromArgb(alpha, level, level, level))
                }
            }
        }
    }
}
