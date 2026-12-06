#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

// Wide mask samples use the same normalized coverage at row tails and exact endpoints.
#test
{
    const Width  = 9
    const Height = 3
    for depth in [2, 4, 16]
    {
        let maximum  = (1_u32 << cast(u32, depth)) - 1
        let rowBytes = (Width * depth + 7) / 8
        var coverage: Array!{u8}
        coverage.resize(cast(u64, rowBytes * Height))
        var samples: [Width * Height] u32
        for y in Height
        {
            for x in Width
            {
                let index = y * Width + x
                let raw   = cast(u32, index * 1597 + 37) & maximum
                samples[index] = raw
                let offset = y * rowBytes + (x * depth) / 8
                if depth == 16
                {
                    coverage[offset]     = cast(u8, raw >> 8)
                    coverage[offset + 1] = cast #wrap(u8, raw)
                }
                else
                {
                    let shift = 8 - depth - ((x * depth) & 7)
                    coverage[offset] |= cast(u8, raw << cast(u32, shift))
                }
            }
        }

        for inverted in [false, true]
        {
            var extra: Array!{u8}
            var color: [Width * Height * 3] u8
            addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 9 /Height 3 /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask 6 0 R", color)
            let decode = inverted ? "[1 0]" : "[0 1]"
            let mask   = Format.toString("/Type /XObject /Subtype /Image /Width 9 /Height 3 /ColorSpace /DeviceGray /BitsPerComponent % /Decode %", depth, decode)
            addStreamObject(ref extra, 6, mask.toString(), coverage.toSlice())
            let content  = "q 9 0 0 3 0 0 cm /Im0 Do Q"
            let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
            let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
            for y in Height
            {
                for x in Width
                {
                    let raw        = samples[y * Width + x]
                    let normalized = inverted ? maximum - raw : raw
                    let expected   = cast(u8, (normalized * 255 + maximum / 2) / maximum)
                    Swag.require(image.pixelColor(x, y).a == expected)
                }
            }
        }
    }
}
