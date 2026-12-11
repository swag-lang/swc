#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func dctColorKeyPdf(width, height: s32, colorName, mask, decode: string, jpeg: [..] const u8, softMask: [..] const u8 = [])->Document
{
    var objects: Array!{u8}
    var dictionary = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /Device% /BitsPerComponent 8 /Filter /DCTDecode /Mask [%] %", width, height, colorName, mask, decode)
    if softMask.count
    {
        dictionary += " /SMask 6 0 R"
        let maskDictionary = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /DeviceGray /BitsPerComponent 8", width, height)
        addStreamObject(ref objects, 6, maskDictionary.toString(), softMask)
    }

    addStreamObject(ref objects, 5, dictionary.toString(), jpeg)
    let content = cast([..] const u8, "q 10 0 0 10 0 0 cm /Im0 Do Q")
    return expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", content, objects.toSlice()).toSlice())
}

private func cmyk16ColorKeyPdf(width, height: s32, samples: [..] const u16, mask: string)->Document
{
    var raw: Array!{u8}
    raw.reserve(samples.count * 2)
    for sample in samples
    {
        raw.add(cast(u8, sample >> 8))
        raw.add(cast(u8, sample & 0xFF))
    }

    var zlib:    Compress.ZLib
    let compressed = #move expect zlib.compress(raw.toSlice())
    var objects: Array!{u8}
    var dictionary = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /DeviceCMYK /BitsPerComponent 16 /Filter /FlateDecode /Decode [1 0 0 1 0.25 0.75 1 0]",
                                     width,
                                     height)
    if mask.count
    {
        dictionary += Format.toString(" /Mask [%]", mask)
    }

    addStreamObject(ref objects, 5, dictionary.toString(), compressed.toSlice())
    let content = cast([..] const u8, "q 5 0 0 2 0 0 cm /Im0 Do Q")
    return expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", content, objects.toSlice(), "[0 0 5 2]").toSlice())
}

// A grayscale JPEG key compares the original sample even when /Decode inverts it.
#test
{
    let jpeg   = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    let source = expect Image.decode(".jpg", jpeg.toSlice(), {keepJpegGrayscale: true})
    let key    = source.pixelColor(7, 7).r
    let mask   = Format.toString("% %", key, key)
    let keyed  = dctColorKeyPdf(source.width, source.height, "Gray", mask.toString(), "/Decode [1 0]", jpeg.toSlice())
    let image  = unwrap onlyItem(keyed.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGBA8)
    var transparent = 0_u64
    for y in source.height
    {
        for x in source.width
        {
            let sample  = source.pixelColor(x, y).r
            let inverse = 255 - sample
            let alpha   = sample == key ? 0_u8 : 255_u8
            Swag.require(image.pixelColor(x, y) == Color.fromArgb(alpha, inverse, inverse, inverse))
            if alpha == 0
            {
                transparent += 1
            }
        }
    }

    Swag.require(transparent > 0 and transparent < source.byteCount)
}

// A DeviceRGB key uses all three channels in PDF order before applying the color ranges.
#test
{
    const Width  = 19
    const Height = 3
    var samples: [Width * Height * 3] u8
    for i in Width * Height
    {
        samples[i * 3]     = cast(u8, 10 + i * 4)
        samples[i * 3 + 1] = cast(u8, 180 - i * 2)
        samples[i * 3 + 2] = cast(u8, 25 + i * 3)
    }

    let source  = Image.create(Width, Height, .RGB8, samples)
    let encoded = expect source.encode(".jpg")
    let jpeg    = encoded.toArray()
    let decoded = expect Image.decode(".jpg", jpeg.toSlice())
    let key     = decoded.pixelColor(10, 0)
    let mask    = Format.toString("% % % % % %", key.r, key.r, key.g, key.g, key.b, key.b)
    let keyed   = dctColorKeyPdf(Width, Height, "RGB", mask.toString(), "/Decode [1 0 0.25 0.75 0.125 0.625]", jpeg.toSlice())
    let image   = unwrap onlyItem(keyed.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGBA8 and image.pixelColor(10, 0).a == 0)
    var opaque = 0_u64
    for y in Height
    {
        for x in Width
        {
            let sample = decoded.pixelColor(x, y)
            let alpha  = sample == key ? 0_u8 : 255_u8
            let green  = cast(u8, (257 + 2 * cast(u32, sample.g)) / 4)
            let blue   = cast(u8, (259 + 4 * cast(u32, sample.b)) / 8)
            Swag.require(image.pixelColor(x, y) == Color.fromArgb(alpha, 255 - sample.r, green, blue))
            if alpha == 255
            {
                opaque += 1
            }
        }
    }

    Swag.require(opaque > 0)

    // /SMask takes precedence over a key that would make every sample transparent.
    var coverage: [Width * Height] u8
    for ref sample in coverage
    {
        deref sample = 137
    }

    let masked      = dctColorKeyPdf(Width, Height, "RGB", "0 255 0 255 0 255", "", jpeg.toSlice(), coverage)
    let maskedImage = unwrap onlyItem(masked.pages[0], .Image).imageValue()
    Swag.require(maskedImage.pixelColor(10, 0) == Color.fromArgb(137, key.r, key.g, key.b))
}

// DeviceCMYK keys compare the ink samples before the PDF Decode ranges are applied.
#test
{
    let jpeg   = expect File.readAllBytes(guiTestFixturePath("cmyk-subsampled-11x13.jpg"))
    let ranges: [4] Math.Vector2 = [{1, 0}, {0, 1}, {0.3, 0.7}, {1, 0}]
    let mapped = expect Jpg.decodeCmyk(jpeg.toSlice(), ranges)
    let key    = "20 20 80 80 140 140 50 50"
    let keyed  = dctColorKeyPdf(11, 13, "CMYK", key, "/Decode [1 0 0 1 0.3 0.7 1 0]", jpeg.toSlice())
    let image  = unwrap onlyItem(keyed.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .BGRA8)
    for y in 13_s32
    {
        for x in 11_s32
        {
            let color = mapped.pixelColor(x, y)
            Swag.require(image.pixelColor(x, y) == Color.fromArgb(0, color.r, color.g, color.b))
        }
    }

    let miss   = dctColorKeyPdf(11, 13, "CMYK", "20 20 80 80 140 140 51 51", "/Decode [1 0 0 1 0.3 0.7 1 0]", jpeg.toSlice())
    let opaque = unwrap onlyItem(miss.pages[0], .Image).imageValue()
    Swag.require(opaque.pixelFormat == .BGRA8)
    for y in 13_s32
    {
        for x in 11_s32
        {
            let color = mapped.pixelColor(x, y)
            Swag.require(opaque.pixelColor(x, y) == Color.fromArgb(255, color.r, color.g, color.b))
        }
    }
}

// Packed RGB compares raw samples, including the scalar tail and impossible bounds.
#test
{
    const Width  = 9
    const Height = 3
    var samples: [Width * Height * 3] u8
    for i in Width * Height
    {
        samples[i * 3]     = cast(u8, 24 + i * 6)
        samples[i * 3 + 1] = cast(u8, 35 + i * 8)
        samples[i * 3 + 2] = cast(u8, 200 - i * 3)
    }

    let source  = Image.create(Width, Height, .RGB8, samples)
    let encoded = expect source.encode(".jpg")
    let jpeg    = encoded.toArray()
    let decoded = expect Image.decode(".jpg", jpeg.toSlice())
    for key, index in ["-10 118 70 300 0 255", "256 300 0 255 0 255", "0 255 185 40 0 255"]
    {
        let document = dctColorKeyPdf(Width, Height, "RGB", key, "/Decode [1 0 0 1 1 0]", jpeg.toSlice())
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        for y in Height
        {
            for x in Width
            {
                let sample = decoded.pixelColor(x, y)
                let alpha  = index == 0 and sample.r <= 118 and sample.g >= 70 ? 0_u8 : 255_u8
                Swag.require(image.pixelColor(x, y) == Color.fromArgb(alpha, 255 - sample.r, sample.g, 255 - sample.b))
            }
        }
    }
}

// CMYK16 color keys are fused into conversion without changing raw-range alpha or Decode colors.
#test
{
    const Samples: [40] u16 = [
        1000, 3000, 5000, 7000,
        2000, 4000, 6000, 8000,
        1500, 3500, 5500, 8001,
        1500, 2999, 5500, 7500,
        1500, 3500, 5500, 7500,
        65535, 0, 5000, 7000,
        0, 65535, 0, 65535,
        1999, 3999, 5999, 7999,
        2001, 4000, 5000, 7000,
        1000, 3000, 6000, 7000]
    let ranges  = "1000 2000 3000 4000 5000 6000 7000 8000"
    let keyed   = cmyk16ColorKeyPdf(5, 2, Samples, ranges)
    let unkeyed = cmyk16ColorKeyPdf(5, 2, Samples, "")
    let image   = unwrap onlyItem(keyed.pages[0], .Image).imageValue()
    let base    = unwrap onlyItem(unkeyed.pages[0], .Image).imageValue()
    for pixel in 10
    {
        var matches = true
        for component in 4
        {
            let raw  = Samples[pixel * 4 + component]
            let low  = cast(u16, 1000 + component * 2000)
            let high = low + 1000
            if raw < low or raw > high
            {
                matches = false
            }
        }

        let x        = cast(s32, pixel % 5)
        let y        = cast(s32, pixel / 5)
        let actual   = image.pixelColor(x, y)
        let expected = base.pixelColor(x, y)
        Swag.require(actual.r == expected.r and actual.g == expected.g and actual.b == expected.b)
        Swag.require(actual.a == (matches ? 0_u8 : 255_u8))
    }

    let saved = #move expect Document.decode((expect keyed.encode()).toSlice())
    let again = unwrap onlyItem(saved.pages[0], .Image).imageValue()
    for y in 2
    {
        for x in 5
        {
            Swag.require(again.pixelColor(x, y) == image.pixelColor(x, y))
        }
    }
}
