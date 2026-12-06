#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func grayKeyedImage(source: [..] const u8, bits: u8, key: string)->Document
{
    var objects: Array!{u8}
    let dictionary = Format.toString("/Type /XObject /Subtype /Image /Width 11 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent % /Decode [1 0] /Mask [%]", bits, key)
    addStreamObject(ref objects, 5, dictionary.toString(), source)
    const Content = "q 11 0 0 2 0 0 cm /Image Do Q"
    let pdf = singlePagePdf("/XObject << /Image 5 0 R >>", cast([..] const u8, Content), objects.toSlice())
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

// Packed two- and four-bit samples expand without consuming the end-of-row padding.
#test
{
    const Width  = 11_u64
    const Height = 2_u64
    for depth in [2_u8, 4]
    {
        let bits    = cast(u64, depth)
        let rowSize = (Width * bits + 7) / 8
        let maximum = (1_u64 << bits) - 1
        var packed: [12] u8
        for y in Height
        {
            for x in Width
            {
                let sample = (3 * x + 7 * y + 2) & maximum
                let bit    = x * bits
                let index  = y * rowSize + bit / 8
                packed[index] |= cast(u8, sample << (8 - bits - bit % 8))
            }
        }

        let document = grayKeyedImage(packed[0 until Height * rowSize], depth, "1 1")
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        for y in Height
        {
            for x in Width
            {
                let sample   = (3 * x + 7 * y + 2) & maximum
                let level    = cast(u8, 255 - sample * 255 / maximum)
                let coverage = sample == 1 ? 0_u8 : 255_u8
                Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)) == Color.fromArgb(coverage, level, level, level))
            }
        }
    }
}

// Sixteen-bit normalization rounds around the low-byte boundary before inverting.
#test
{
    const Samples: [22] u16 = [0, 127, 128, 129, 256, 257, 32767, 32768, 32769, 65406, 65407,
                               65535, 32767, 32768, 32640, 32641, 65408, 65409, 65410, 58501, 20991, 128]
    var packed: [44] u8
    for sample, i in Samples
    {
        packed[i * 2]     = cast(u8, sample >> 8)
        packed[i * 2 + 1] = cast(u8, sample & 255)
    }

    let document = grayKeyedImage(packed, 16, "32767 32768")
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for sample, i in Samples
    {
        let level    = cast(u8, 255 - (cast(u32, sample) + 128) / 257)
        let coverage = sample == 32767 or sample == 32768 ? 0_u8 : 255_u8
        Swag.require(image.pixelColor(cast(s32, i % 11), cast(s32, i / 11)) == Color.fromArgb(coverage, level, level, level))
    }
}

// Keys covering every sample or none fill the entire plane at each packed depth.
#test
{
    var zeros: [44] u8
    for bits in [1_u8, 2, 4, 16]
    {
        for key, i in ["-40 66000", "-40 -1", "3 0", "66000 67000"]
        {
            let document = grayKeyedImage(zeros, bits, key)
            let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
            let alpha    = i == 0 ? 0_u8 : 255_u8
            for y in 2_s32
            {
                for x in 11_s32
                {
                    Swag.require(image.pixelColor(x, y) == Color.fromArgb(alpha, 255, 255, 255))
                }
            }
        }
    }
}
