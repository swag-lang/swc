#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Both sides of every transfer threshold must round exactly as the scalar formula.
#test
{
    for bin in LabGammaBins
    {
        let start = cast(f32, bin) / LabGammaBins
        let mid   = (cast(f32, bin) + 0.5) / LabGammaBins
        Swag.require(linearSrgbByte(start) == labGammaByte(start))
        Swag.require(linearSrgbByte(mid) == labGammaByte(mid))
        let threshold = LabGamma.thresholds[bin]
        if threshold <= 1
        {
            let bits = cast #bit(u32, threshold)
            for offset in 17_u32
            {
                let value = cast #bit(f32, bits - 8 + offset)
                Swag.require(linearSrgbByte(value) == labGammaByte(Math.clamp(value, 0.0, 1.0)))
            }
        }
    }

    Swag.require(linearSrgbByte(-0.2) == 0)
    Swag.require(linearSrgbByte(1.0) == 255 and linearSrgbByte(1.2) == 255)
}

// Decode transforms the color triplet, while an image key still sees the raw eight-bit samples.
#test
{
    const Width         = 17
    const Height        = 19
    const Low:  [3] f32 = [3.75, 80.25, -96.75]
    const High: [3] f32 = [94.25, -87.5, 91.25]
    var samples: [Width * Height * 3] u8
    for i in samples.count
    {
        samples[i] = cast(u8, (i * 73 + i / 37) & 255)
    }

    const Dict    = "/Type /XObject /Subtype /Image /Width 17 /Height 19 /ColorSpace [/Lab << /WhitePoint [0.9642 1 0.8249] >>] /BitsPerComponent 8 /Decode [3.75 94.25 80.25 -87.5 -96.75 91.25] /Mask [0 127 0 255 0 255]"
    const Content = "q 17 0 0 19 0 0 cm /Im0 Do Q"
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Dict, samples)
    let pdf      = singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, Content), objects.toSlice())
    let document = expect Document.decode(pdf.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for i in Width * Height
    {
        var normalized: [3] f32
        var expected:   [3] u8
        for channel in 3
        {
            normalized[channel] = Low[channel] + cast(f32, samples[i * 3 + channel]) * (High[channel] - Low[channel]) / 255.0
        }

        labToRgb(normalized[0], normalized[1], normalized[2], expected)
        let alpha  = samples[i * 3] <= 127 ? 0_u8 : 255_u8
        let actual = image.pixelColor(cast(s32, i % Width), cast(s32, i / Width))
        Swag.require(actual == Color.fromArgb(alpha, expected[0], expected[1], expected[2]))
    }
}
