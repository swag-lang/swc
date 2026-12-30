using Core, Core.Math, Pixel, Pdf

// Builds a page holding a single image XObject, drawn over the unit square.
private func imageDocument(dictionary: string, samples: [..] const u8)->Document
{
    var extra: Array!{u8}
    addStreamObject(ref extra, 5, dictionary, samples)

    let content = "q 10 0 0 10 0 0 cm /Im0 Do Q"
    return expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
}

// Untagged pixels retain their order as None and Up rows compact into the input buffer.
#test
{
    const Width  = 21
    const Height = 3
    var rows: [(Width + 1) * Height] u8
    for y in Height
    {
        let row = y * (Width + 1)
        rows[row] = y == 1 ? 2 : 0
        for x in Width
        {
            let sample = cast(u8, (x * 7 + y * 83) & 255)
            let above  = cast(u8, (x * 7) & 255)
            rows[row + x + 1] = y == 1 ? sample - #wrap above : sample
        }
    }

    var zlib: Compress.ZLib
    let encoded    = expect zlib.compress(rows)
    let dictionary = "/Type /XObject /Subtype /Image /Width 21 /Height 3 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode /DecodeParms << /Predictor 15 /Columns 21 >>"
    let document   = imageDocument(dictionary, encoded.toSlice())
    let image      = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.width == Width and image.height == Height)
    for y in Height
    {
        for x in Width
        {
            let wanted = cast(u8, (x * 7 + y * 83) & 255)
            Swag.require(image.pixelColor(x, y).r == wanted)
        }
    }
}

// Deflate-owned RGB rows can be moved into the image and inverted with an odd middle row.
#test
{
    const Width  = 7
    const Height = 3
    var samples: [Width * Height * 3] u8
    for sample in samples.count
    {
        samples[sample] = cast(u8, (sample * 37 + 13) & 255)
    }

    var zlib: Compress.ZLib
    let encoded    = expect zlib.compress(samples)
    let dictionary = "/Type /XObject /Subtype /Image /Width 7 /Height 3 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Decode [1 0 1 0 1 0]"
    let document   = imageDocument(dictionary, encoded.toSlice())
    let image      = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.width == Width and image.height == Height)
    for y in Height
    {
        for x in Width
        {
            let at    = (y * Width + x) * 3
            let color = image.pixelColor(x, y)
            Swag.require(color.r == ~samples[at] and color.g == ~samples[at + 1] and color.b == ~samples[at + 2])
        }
    }
}

// Every bit depth expands to the same eight-bit samples.
#test
{
    // Nine samples per row exercise a complete byte, a tail bit, and nonzero padding.
    let oneBit: [4] u8 = [0b1010_1010, 0xFF, 0b0101_0101, 0x7F]
    for decode in ["", "/Decode [1 0]"]
    {
        let dictionary = Format.toString("/Type /XObject /Subtype /Image /Width 9 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 1 %", decode)
        let bilevel    = imageDocument(dictionary.toString(), oneBit)
        let image      = unwrap onlyItem(bilevel.pages[0], .Image).imageValue()
        Swag.require(image.width == 9 and image.height == 2 and image.pixelFormat == .Gray8)
        for y in 2
        {
            for x in 9
            {
                let isWhite = ((x + y) % 2 == 0) == (decode == "")
                let wanted  = isWhite ? 255_u8 : 0_u8
                let pixel   = image.pixelColor(cast(s32, x), cast(s32, y))
                Swag.require(pixel.r == wanted and pixel.g == wanted and pixel.b == wanted)
            }
        }
    }

    // Four-bit samples: 0, 5, 10, and 15 sixteenths of full intensity.
    let fourBit: [2] u8 = [0x05, 0xAF]
    let quantized       = imageDocument("/Type /XObject /Subtype /Image /Width 4 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 4", fourBit)
    let quantizedImage  = unwrap onlyItem(quantized.pages[0], .Image).imageValue()
    Swag.require(quantizedImage.pixelColor(0, 0).r == 0)
    Swag.require(quantizedImage.pixelColor(3, 0).r == 255)
    Swag.require(quantizedImage.pixelColor(1, 0).r == 85)

    // Sixteen-bit samples are read most significant byte first and scaled down to eight bits.
    let sixteenBit: [6] u8 = [0x00, 0x00, 0x80, 0x00, 0xFF, 0xFF]
    let deep      = imageDocument("/Type /XObject /Subtype /Image /Width 3 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 16", sixteenBit)
    let deepImage = unwrap onlyItem(deep.pages[0], .Image).imageValue()
    Swag.require(deepImage.pixelColor(0, 0).r == 0)
    Swag.require(deepImage.pixelColor(1, 0).r == 128)
    Swag.require(deepImage.pixelColor(2, 0).r == 255)
}

// A `/Decode` array remaps the samples before they become a color.
#test
{
    let samples: [2] u8 = [0, 255]
    let inverted        = imageDocument("/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /Decode [1 0]", samples)
    let image           = unwrap onlyItem(inverted.pages[0], .Image).imageValue()
    Swag.require(image.pixelColor(0, 0).r == 255)
    Swag.require(image.pixelColor(1, 0).r == 0)
}

// The default eight-bit device-space fast paths match their scalar definitions for every tail.
#test
{
    var graySource:   [80] u8
    var grayActual:   [240] u8
    var grayExpected: [240] u8
    for index in graySource.count
    {
        graySource[index] = cast(u8, ((cast(u64, index) * 37 + 11) & 0xFF))
    }

    for idx in 65
    {
        for index in grayActual.count
        {
            grayActual[index]   = 0xA5
            grayExpected[index] = 0xA5
        }

        expandGray8(grayActual.buffer, graySource.buffer, idx)
        for i in idx
        {
            grayExpected[i * 3 + 0] = graySource[i]
            grayExpected[i * 3 + 1] = graySource[i]
            grayExpected[i * 3 + 2] = graySource[i]
        }

        Swag.require(Memory.compare(grayActual.buffer, grayExpected.buffer, #sizeof(grayActual)) == 0)
    }

    var cmykSource:   [80] u8
    var cmykActual:   [64] u8
    var cmykExpected: [64] u8
    for index in cmykSource.count
    {
        cmykSource[index] = cast(u8, ((cast(u64, index) * 53 + 19) & 0xFF))
    }

    for length in 21
    {
        for index in cmykActual.count
        {
            cmykActual[index]   = 0x5A
            cmykExpected[index] = 0x5A
        }

        expandCmyk8(cmykActual.buffer, cmykSource.buffer, length)
        for i in length
        {
            let src = i * 4
            cmykToRgb(cast(f32, cmykSource[src + 0]) / 255.0, cast(f32, cmykSource[src + 1]) / 255.0, cast(f32, cmykSource[src + 2]) / 255.0, cast(f32, cmykSource[src + 3]) / 255.0, cmykExpected[i * 3 until i * 3 + 3])
        }

        Swag.require(Memory.compare(cmykActual.buffer, cmykExpected.buffer, #sizeof(cmykActual)) == 0)
    }
}

// Saturating C+K is exactly the scalar floating-point definition for every eight-bit pair.
#test
{
    var source: [16] u8
    var actual: [12] u8
    var scalar: [3] u8
    for component in 256
    {
        for black in 256
        {
            for pixel in 4
            {
                source[pixel * 4 + 0] = cast(u8, component)
                source[pixel * 4 + 1] = cast(u8, component)
                source[pixel * 4 + 2] = cast(u8, component)
                source[pixel * 4 + 3] = cast(u8, black)
            }

            expandCmyk8(actual.buffer, source.buffer, 4)
            cmykToRgb(cast(f32, component) / 255.0, cast(f32, component) / 255.0, cast(f32, component) / 255.0, cast(f32, black) / 255.0, scalar)
            for index in actual.count
            {
                Swag.require(actual[index] == scalar[index % 3])
            }
        }
    }
}

// Every sixteen-bit sample agrees with the floating-point color conversion.
#test
{
    var source: [512] u8
    var actual: [256] u8
    for high in 256
    {
        for low in 256
        {
            source[low * 2]     = cast(u8, high)
            source[low * 2 + 1] = cast(u8, low)
        }

        quantizeSamples16(actual.buffer, source.buffer, actual.count)
        for low in 256
        {
            let value = cast(f32, high * 256 + low) / 65535.0
            Swag.require(actual[low] == componentByte(value))
        }
    }
}

// Sixteen-bit RGB quantization consumes a full vector and the row's final samples.
#test
{
    var samples: [42] u8
    for pixel in 7
    {
        samples[pixel * 6 + 0] = 0x00
        samples[pixel * 6 + 1] = 0x81
        samples[pixel * 6 + 2] = 0xFF
        samples[pixel * 6 + 3] = 0x7E
        samples[pixel * 6 + 4] = 0x80
        samples[pixel * 6 + 5] = 0x80
    }

    let document = imageDocument("/Type /XObject /Subtype /Image /Width 7 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 16", samples)
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for pixel in 7
    {
        Swag.require(image.pixelColor(cast(s32, pixel), 0) == Color.fromRgb(1, 254, 128))
    }
}

// DeviceCMYK uses four-pixel blocks and preserves the final partial block.
#test
{
    let samples: [20] u8 = [
        0, 0, 0, 0,
        0, 0, 0, 255,
        0, 255, 255, 0,
        255, 0, 255, 0,
        255, 255, 0, 0]
    let document = imageDocument("/Type /XObject /Subtype /Image /Width 5 /Height 1 /ColorSpace /DeviceCMYK /BitsPerComponent 8", samples)
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelColor(0, 0) == Color.fromRgb(255, 255, 255))
    Swag.require(image.pixelColor(1, 0) == Color.fromRgb(0, 0, 0))
    Swag.require(image.pixelColor(2, 0) == Color.fromRgb(255, 0, 0))
    Swag.require(image.pixelColor(3, 0) == Color.fromRgb(0, 255, 0))
    Swag.require(image.pixelColor(4, 0) == Color.fromRgb(0, 0, 255))
}

// CMYK color keys compare all four inclusive raw sample ranges in four-pixel groups.
#test
{
    const Samples: [40] u8 = [
        0, 20, 30, 40,
        15, 30, 40, 50,
        16, 25, 35, 45,
        10, 19, 35, 45,
        10, 25, 41, 45,
        10, 25, 35, 51,
        255, 25, 35, 45,
        10, 25, 35, 45,
        11, 25, 35, 45,
        12, 25, 35, 45]
    const Expected: [10] u8 = [0, 0, 255, 255, 255, 255, 255, 0, 0, 0]
    let dictionary = """

        /Type /XObject /Subtype /Image /Width 5 /Height 2
        /ColorSpace /DeviceCMYK /BitsPerComponent 8 /Mask [-5 15 20 30 30 40 40 50]

        """
    let document   = imageDocument(dictionary, Samples)
    let image      = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for i in Expected.count
    {
        Swag.require(image.pixelColor(cast(s32, i % 5), cast(s32, i / 5)).a == Expected[i])
    }

    let impossible = imageDocument("""

        /Type /XObject /Subtype /Image /Width 5 /Height 2
        /ColorSpace /DeviceCMYK /BitsPerComponent 8 /Mask [0 255 0 255 0 255 300 350]

        """, Samples)
    let opaque     = unwrap onlyItem(impossible.pages[0], .Image).imageValue()
    for y in 2
    {
        for x in 5
        {
            Swag.require(opaque.pixelColor(cast(s32, x), cast(s32, y)).a == 255)
        }
    }
}

// A four-bit Indexed row expands high nibble first and discards odd-width padding.
#test
{
    const Height     = 17
    const RowBytes   = 9
    const Samples    = [0_u8, 3, 4, 11, 12, 15]
    const Indices    = [2, 2, 1, 1, 0, 0]
    const Dictionary = "/Type /XObject /Subtype /Image /Width % /Height 17 /ColorSpace [/Indexed /DeviceRGB 2 <0D253B 475965 6D7F97>] /BitsPerComponent 4 /Decode [2 0]"
    let palette = [Color.fromRgb(13, 37, 59), Color.fromRgb(71, 89, 101), Color.fromRgb(109, 127, 151)]
    for width in [17, 18]
    {
        var rows: [RowBytes * Height] u8
        for y in Height
        {
            for i in RowBytes
            {
                let x    = i * 2
                let high = Samples[(x + y) % Samples.count]
                let low  = x + 1 < width ? Samples[(x + y + 1) % Samples.count] : 15
                rows[y * RowBytes + i] = (high << 4) | low
            }
        }

        let document = imageDocument(Format.toString(Dictionary, width).toString(), rows)
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        for y in Height
        {
            for x in width
            {
                let expected = palette[Indices[(x + y) % Indices.count]]
                Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)) == expected)
            }
        }
    }
}

// An indexed image reads its colors from the palette its color space carries.
#test
{
    let samples: [4] u8 = [0, 1, 2, 1]
    let palette         = "/ColorSpace [/Indexed /DeviceRGB 2 <FF0000 00FF00 0000FF>]"
    let document        = imageDocument(Format.toString("/Type /XObject /Subtype /Image /Width 4 /Height 1 % /BitsPerComponent 8", palette).toString(), samples)
    let image           = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelColor(0, 0).r == 255 and image.pixelColor(0, 0).g == 0)
    Swag.require(image.pixelColor(1, 0).g == 255 and image.pixelColor(1, 0).r == 0)
    Swag.require(image.pixelColor(2, 0).b == 255)
    Swag.require(image.pixelColor(3, 0).g == 255)
}

// Wide indexed rows preserve the Decode mapping, including short tails and out-of-palette indices.
#test
{
    const Samples    = [0_u8, 42, 43, 127, 128, 212, 213, 255]
    const Indices    = [2, 2, 2, 2, 1, 1, 0, 0]
    const Dictionary = "/Type /XObject /Subtype /Image /Width % /Height 2 /ColorSpace [/Indexed /DeviceRGB 2 <0D253B 475965 6D7F97>] /BitsPerComponent 8 /Decode [3 0]"
    let palette = [Color.fromRgb(13, 37, 59), Color.fromRgb(71, 89, 101), Color.fromRgb(109, 127, 151)]
    var pixels: [74] u8
    for width in [1, 4, 5, 15, 16, 17, 37]
    {
        for i in width * 2
        {
            pixels[i] = Samples[i % Samples.count]
        }

        let document = imageDocument(Format.toString(Dictionary, width).toString(), pixels[0 until width * 2])
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        for y in 2
        {
            for x in width
            {
                let expected = palette[Indices[(y * width + x) % Indices.count]]
                Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)) == expected)
            }
        }
    }
}

// The palette mapping honors Decode, while the color key sees the packed sample.
#test
{
    let samples: [4] u8 = [0x07, 0xFD, 0x38, 0xE5]
    let dictionary      = "/Type /XObject /Subtype /Image /Width 3 /Height 2 /ColorSpace [/Indexed /DeviceRGB 2 <FF0000 00FF00 0000FF>] /BitsPerComponent 4 /Decode [2 0] /Mask [7 7]"
    let document        = imageDocument(dictionary, samples)
    let image           = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelColor(0, 0) == Color.fromRgb(0, 0, 255))
    Swag.require(image.pixelColor(1, 0).a == 0)
    Swag.require(image.pixelColor(2, 0) == Color.fromRgb(255, 0, 0))
    Swag.require(image.pixelColor(0, 1) == Color.fromRgb(0, 0, 255))
    Swag.require(image.pixelColor(1, 1) == Color.fromRgb(0, 255, 0))
    Swag.require(image.pixelColor(2, 1) == Color.fromRgb(255, 0, 0))
}

// An ICCBased space is reduced to the family its component count names.
#test
{
    var extra: Array!{u8}
    addStreamObject(ref extra, 6, "/N 3", cast([..] const u8, "profile bytes ignored"))
    addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace [/ICCBased 6 0 R] /BitsPerComponent 8", [10_u8, 20, 30])

    let content  = "q 10 0 0 10 0 0 cm /Im0 Do Q"
    let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelColor(0, 0).r == 10 and
                 image.pixelColor(0, 0).g == 20 and
                 image.pixelColor(0, 0).b == 30)
}

// A stencil mask paints the fill color where its samples are zero, and nothing elsewhere.
#test
{
    let samples: [1] u8 = [0b0100_0000]
    var extra:   Array!{u8}
    addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 2 /Height 1 /ImageMask true", samples)

    let content  = "q 1 0 0 rg 10 0 0 10 0 0 cm /Im0 Do Q"
    let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGBA8)

    let painted = image.pixelColor(0, 0)
    Swag.require(painted.a == 255 and painted.r == 255 and painted.g == 0)
    Swag.require(image.pixelColor(1, 0).a == 0)
}

// A stencil XObject shares its tint only with matching uses and otherwise shares coverage.
#test
{
    const Samples = [0x55_u8, 0xAA]
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /Width 8 /Height 2 /ImageMask true /Decode [1 0]", Samples)
    let content = "8 0 0 2 0 0 cm 1 0 0 rg /Mask Do 0 1 0 rg /Mask Do 1 0 0 rg /Mask Do"
    let bytes   = singlePagePdf("/XObject << /Mask 5 0 R >>", cast([..] const u8, content), objects.toSlice())
    var parser:   PdfParser
    var metadata: Pdf.Metadata
    var sources:  Array!{PageSource}
    parser.bytes = bytes.toSlice()
    expect indexDocument(ref parser, ref metadata, ref sources)

    for _ in 2
    {
        let page = expect decodePage(ref parser, sources[0], .Complete)
        Swag.require(page.items.count == 3 and
                     parser.stencilPlanes.count == 1 and
                     parser.tintedStencils.count == 2)
        let red   = unwrap page.items[0].imageValue()
        let green = unwrap page.items[1].imageValue()
        Swag.require(red == page.items[2].imageValue() and red != green)
        for y in 2
        {
            for x in 8
            {
                let a = (x + y) & 1 ? 255_u8 : 0_u8
                Swag.require(red.pixelColor(x, y) == Color.fromArgb(a, 255, 0, 0))
                Swag.require(green.pixelColor(x, y) == Color.fromArgb(a, 0, 255, 0))
            }
        }
    }
}

// Stencil colors and coverage survive row padding and SIMD block boundaries.
#test
{
    for width in [1_u64, 3, 4, 5, 7, 8, 17]
    {
        let rowBytes = (width + 7) / 8
        var samples: [6] u8
        for y in 2_u32
        {
            for x in width
            {
                if (x + y) % 3 == 1
                {
                    samples[y * rowBytes + x / 8] |= cast(u8, 1 << (7 - x % 8))
                }
            }
        }

        var extra: Array!{u8}
        addStreamObject(ref extra, 5, Format.toString("/Type /XObject /Subtype /Image /Width % /Height 2 /ImageMask true", width).toString(), samples[0 until rowBytes * 2])
        let content  = "q 1 0.5 0 rg 10 0 0 10 0 0 cm /Im0 Do Q"
        let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        for y in 2_u32
        {
            for x in width
            {
                let color = image.pixelColor(cast(s32, x), cast(s32, y))
                Swag.require(color.r == 255 and color.g == 128 and color.b == 0)
                Swag.require(color.a == ((x + y) % 3 == 1 ? 0 : 255))
            }
        }
    }

    var extra: Array!{u8}
    addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 5 /Height 1 /ImageMask true /Decode [0.25 0.75]", [0x50_u8])
    let content  = "q 1 0.5 0 rg 10 0 0 10 0 0 cm /Im0 Do Q"
    let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for x in 5
    {
        Swag.require(image.pixelColor(cast(s32, x), 0).a == (x % 2 ? 64 : 191))
    }
}

// Every packed stencil byte expands in most-significant-bit-first order.
#test
{
    var samples: [256] u8
    for i in 256
    {
        samples[i] = cast(u8, i)
    }

    var extra: Array!{u8}
    addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 2048 /Height 1 /ImageMask true", samples)
    let content  = "q 1 0 0 rg 10 0 0 10 0 0 cm /Im0 Do Q"
    let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for x in 2048
    {
        let bit = (samples[x / 8] >> (7 - x % 8)) & 1
        Swag.require(image.pixelColor(cast(s32, x), 0).a == (bit == 0 ? 255 : 0))
    }
}

// One-bit soft masks honor both decode directions and padded row boundaries.
#test
{
    var bits:    [256] u8
    var samples: [2048] u8
    for i in 256
    {
        bits[i] = cast(u8, i)
    }

    for i in 2048
    {
        samples[i] = 100
    }

    for decode in ["", "/Decode [1 0]"]
    {
        var extra: Array!{u8}
        addStreamObject(ref extra, 6, Format.toString("/Type /XObject /Subtype /Image /Width 2048 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 1 %", decode).toString(), bits)
        addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 2048 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /SMask 6 0 R", samples)
        let content  = "q 10 0 0 10 0 0 cm /Im0 Do Q"
        let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        for x in 2048
        {
            let bit   = (bits[x / 8] >> (7 - x % 8)) & 1
            let alpha = (bit == 0) == (decode == "/Decode [1 0]") ? 255 : 0
            Swag.require(image.pixelColor(cast(s32, x), 0).a == alpha)
        }
    }

    let rows:  [6] u8 = [0xAA, 0xF0, 0x80, 0x55, 0x0F, 0x00]
    var extra: Array!{u8}
    addStreamObject(ref extra, 6, "/Type /XObject /Subtype /Image /Width 17 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 1", rows)
    addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 17 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /SMask 6 0 R", samples[0 until 34])
    let content  = "q 10 0 0 10 0 0 cm /Im0 Do Q"
    let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for y in 2
    {
        for x in 17
        {
            let bit = (rows[y * 3 + x / 8] >> (7 - x % 8)) & 1
            Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)).a == (bit == 0 ? 0 : 255))
        }
    }
}

// A soft mask becomes the alpha channel, resampled to the size of the image it covers.
#test
{
    var extra: Array!{u8}
    addStreamObject(ref extra, 6, "/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8", [0_u8, 255])
    addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 4 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /SMask 6 0 R", [10_u8, 20, 30, 40])

    let content  = "q 10 0 0 10 0 0 cm /Im0 Do Q"
    let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGBA8)
    Swag.require(image.pixelColor(0, 0).a == 0 and image.pixelColor(1, 0).a == 0)
    Swag.require(image.pixelColor(2, 0).a == 255 and image.pixelColor(3, 0).a == 255)
    Swag.require(image.pixelColor(3, 0).r == 40)
}

// RGB and coverage samples combine correctly across row and SIMD block boundaries.
#test
{
    for width in [1_u64, 4, 5, 6, 7, 8, 9, 15, 16, 17, 19]
    {
        var samples:  [114] u8
        var coverage: [38] u8
        for i in width * 2
        {
            samples[i * 3 + 0] = cast(u8, (i * 17 + 11) % 256)
            samples[i * 3 + 1] = cast(u8, (i * 29 + 31) % 256)
            samples[i * 3 + 2] = cast(u8, (i * 43 + 47) % 256)
            coverage[i]        = cast(u8, (i * 53 + 71) % 256)
        }

        var extra: Array!{u8}
        addStreamObject(ref extra, 6, Format.toString("/Type /XObject /Subtype /Image /Width % /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8", width).toString(), coverage[0 until width * 2])
        addStreamObject(ref extra, 5, Format.toString("/Type /XObject /Subtype /Image /Width % /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Mask [0 255 0 255 0 255] /SMask 6 0 R", width).toString(), samples[0 until width * 6])
        let content  = "q 10 0 0 10 0 0 cm /Im0 Do Q"
        let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        for y in 2_u32
        {
            for x in width
            {
                let index = y * width + x
                let color = image.pixelColor(cast(s32, x), cast(s32, y))
                Swag.require(color.r == samples[index * 3 + 0] and color.g == samples[index * 3 + 1])
                Swag.require(color.b == samples[index * 3 + 2] and color.a == coverage[index])
            }
        }
    }
}

// All eight-bit coverage values survive identity decoding; inversion still remaps them.
#test
{
    var samples: [256] u8
    var colors:  [256] u8
    for i in 256
    {
        samples[i] = cast(u8, i)
        colors[i]  = 123
    }

    for decode in ["", "/Decode [0 1]", "/Decode [1 0]"]
    {
        for width in [15_u64, 16, 17, 256]
        {
            var extra: Array!{u8}
            addStreamObject(ref extra, 6, Format.toString("/Type /XObject /Subtype /Image /Width % /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 %", width, decode).toString(), samples[0 until width])
            addStreamObject(ref extra, 5, Format.toString("/Type /XObject /Subtype /Image /Width % /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /SMask 6 0 R", width).toString(), colors[0 until width])
            let content  = "q 10 0 0 10 0 0 cm /Im0 Do Q"
            let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
            let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
            for i in width
            {
                let expected = decode == "/Decode [1 0]" ? 255 - i : i
                Swag.require(image.pixelColor(cast(s32, i), 0).a == cast(u8, expected))
            }
        }
    }
}

// Eight-bit color keys honor inclusive ranges, out-of-range bounds and block tails.
#test
{
    var samples: [256] u8
    for i in 256
    {
        samples[i] = cast(u8, i)
    }

    let lows:  [8] s64 = [-2, 254, 10, 300, 10, -500, 0, 128]
    let highs: [8] s64 = [3, 300, 20, 500, 9, -1, 255, 128]
    for range in 8
    {
        for width in [15_u64, 16, 17, 256]
        {
            let dictionary = Format.toString("/Type /XObject /Subtype /Image /Width % /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /Mask [% %]", width, lows[range], highs[range])
            let document   = imageDocument(dictionary.toString(), samples[0 until width])
            let image      = unwrap onlyItem(document.pages[0], .Image).imageValue()
            for i in width
            {
                let masked = cast(s64, i) >= lows[range] and cast(s64, i) <= highs[range]
                Swag.require(image.pixelColor(cast(s32, i), 0).a == (masked ? 0 : 255))
            }
        }
    }
}

// Indexed samples use their raw indices for the color key, across row boundaries.
#test
{
    var samples: [34] u8
    for i in 34
    {
        samples[i] = cast(u8, i % 3)
    }

    let dictionary = "/Type /XObject /Subtype /Image /Width 17 /Height 2 /ColorSpace [/Indexed /DeviceRGB 2 <FF0000 00FF00 0000FF>] /BitsPerComponent 8 /Mask [1 1]"
    let document   = imageDocument(dictionary, samples)
    let image      = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for y in 2
    {
        for x in 17
        {
            Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)).a == (samples[y * 17 + x] == 1 ? 0 : 255))
        }
    }
}

// Mask resampling picks the expected row and column at different dimensions.
#test
{
    let coverage: [4] u8  = [0, 64, 128, 255]
    let samples:  [15] u8 = [100, 100, 100, 100, 100, 100, 100, 100, 100, 100, 100, 100, 100, 100, 100]
    var extra:    Array!{u8}
    addStreamObject(ref extra, 6, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8", coverage)
    addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 5 /Height 3 /ColorSpace /DeviceGray /BitsPerComponent 8 /SMask 6 0 R", samples)
    let content  = "q 10 0 0 10 0 0 cm /Im0 Do Q"
    let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for y in 3
    {
        for x in 5
        {
            Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)).a == coverage[(y * 2 / 3) * 2 + x * 2 / 5])
        }
    }

    let larger:  [15] u8 = [0, 15, 30, 45, 60, 75, 90, 105, 120, 135, 150, 165, 180, 195, 210]
    var reduced: Array!{u8}
    addStreamObject(ref reduced, 6, "/Type /XObject /Subtype /Image /Width 5 /Height 3 /ColorSpace /DeviceGray /BitsPerComponent 8", larger)
    addStreamObject(ref reduced, 5, "/Type /XObject /Subtype /Image /Width 3 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /SMask 6 0 R", samples[0 until 6])
    let reducedDocument = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), reduced.toSlice()).toSlice())
    let reducedImage    = unwrap onlyItem(reducedDocument.pages[0], .Image).imageValue()
    for y in 2
    {
        for x in 3
        {
            Swag.require(reducedImage.pixelColor(cast(s32, x), cast(s32, y)).a == larger[(y * 3 / 2) * 5 + x * 5 / 3])
        }
    }
}

// Horizontal mask resampling preserves the exact source index in both directions.
#test
{
    let sourceWidths: [8] u64 = [1, 2, 3, 7, 11, 13, 16, 17]
    let targetWidths: [8] u64 = [17, 5, 16, 3, 7, 13, 3, 1]
    for caseIndex in sourceWidths.count
    {
        let sourceWidth = sourceWidths[caseIndex]
        let targetWidth = targetWidths[caseIndex]
        var coverage: [34] u8
        var samples:  [34] u8
        for i in sourceWidth * 2
        {
            coverage[i] = cast(u8, i * 7)
        }

        for i in targetWidth * 2
        {
            samples[i] = 100
        }

        var extra: Array!{u8}
        addStreamObject(ref extra, 6, Format.toString("/Type /XObject /Subtype /Image /Width % /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8", sourceWidth).toString(), coverage[0 until sourceWidth * 2])
        addStreamObject(ref extra, 5, Format.toString("/Type /XObject /Subtype /Image /Width % /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /SMask 6 0 R", targetWidth).toString(), samples[0 until targetWidth * 2])
        let content  = "q 10 0 0 10 0 0 cm /Im0 Do Q"
        let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        for y in 2_u32
        {
            for x in targetWidth
            {
                Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)).a == coverage[y * sourceWidth + x * sourceWidth / targetWidth])
            }
        }
    }
}

// An inverted RGB Decode keeps the row and channel order. Its color key sees the raw samples.
#test
{
    const Width  = 7
    const Height = 2
    const Red: [Width] u8 = [0, 99, 100, 142, 180, 181, 255]
    var samples: [Width * Height * 3] u8
    for y in Height
    {
        for x in Width
        {
            let pixel = (y * Width + x) * 3
            samples[pixel + 0] = Red[x]
            samples[pixel + 1] = y == 0 ? 60 : 59
            samples[pixel + 2] = cast(u8, 128 + x + y)
        }
    }

    var zlib: Compress.ZLib
    let packed = expect zlib.compress(samples)
    const Dictionary = "/Type /XObject /Subtype /Image /Width 7 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Decode [1 0 1 0 1 0]"
    let direct = imageDocument(Dictionary, packed.toSlice())
    let keyed  = imageDocument(Format.toString("% /Mask [100 180 60 255 -100 500]", Dictionary).toString(), packed.toSlice())
    let opaque = unwrap onlyItem(direct.pages[0], .Image).imageValue()
    let masked = unwrap onlyItem(keyed.pages[0], .Image).imageValue()
    for y in Height
    {
        for x in Width
        {
            let color = opaque.pixelColor(cast(s32, x), cast(s32, y))
            let key   = masked.pixelColor(cast(s32, x), cast(s32, y))
            Swag.require(color == Color.fromRgb(255 - Red[x], y == 0 ? 195 : 196, cast(u8, 127 - x - y)))
            Swag.require(key.r == color.r and key.g == color.g and key.b == color.b)
            Swag.require(key.a == (y == 0 and x >= 2 and x <= 4 ? 0 : 255))
        }
    }
}

// Custom RGB ranges remap every level after the raw color key has been evaluated.
#test
{
    const Width  = 257
    const Height = 2
    var samples: [Width * Height * 3] u8
    for i in Width * Height
    {
        samples[3 * i]     = cast(u8, i & 255)
        samples[3 * i + 1] = cast(u8, (i + 19) & 255)
        samples[3 * i + 2] = cast(u8, (i + 60) & 255)
    }

    var objects: Array!{u8}
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /Width 257 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Decode [0.07 0.86 0.93 0.49 -0.17 1.08] /Mask [31 40 50 59 91 100]", samples)
    const Content = "q 257 0 0 2 0 0 cm /Image Do Q"
    let source   = singlePagePdf("/XObject << /Image 5 0 R >>", cast([..] const u8, Content), objects.toSlice())
    let document = expect Document.decode(source.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    for i in Width * Height
    {
        let red   = cast(f32, samples[3 * i])
        let green = cast(f32, samples[3 * i + 1])
        let blue  = cast(f32, samples[3 * i + 2])
        let r     = componentByte(0.07 + red * (0.86_f32 - 0.07_f32) / 255.0)
        let g     = componentByte(0.93 + green * (0.49_f32 - 0.93_f32) / 255.0)
        let b     = componentByte(-0.17 + blue * (1.08_f32 + 0.17_f32) / 255.0)
        let alpha = red >= 31 and red <= 40 ? 0_u8 : 255_u8
        Swag.require(image.pixelColor(cast(s32, i % Width), cast(s32, i / Width)) == Color.fromArgb(alpha, r, g, b))
    }
}

// A color key mask turns the sample ranges it names transparent.
#test
{
    let samples: [3] u8 = [10, 200, 30]
    let document        = imageDocument("/Type /XObject /Subtype /Image /Width 3 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /Mask [150 255]", samples)
    let image           = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGBA8)
    Swag.require(image.pixelColor(0, 0).a == 255)
    Swag.require(image.pixelColor(1, 0).a == 0)
    Swag.require(image.pixelColor(2, 0).a == 255)
}

// An inline image carries its dictionary in the content stream, with abbreviated keys.
#test
{
    var content: Array!{u8}
    content.add(cast([..] const u8, "q 20 0 0 10 0 0 cm BI /W 2 /H 1 /CS /RGB /BPC 8 ID "))
    content.add([255_u8, 0, 0, 0, 0, 255])
    content.add(cast([..] const u8, " EI Q"))

    let document = expect Document.decode(singlePagePdf("", content.toSlice(), "").toSlice())
    let item     = onlyItem(document.pages[0], .Image)
    let image    = unwrap item.imageValue()
    Swag.require(image.width == 2 and image.height == 1)
    Swag.require(image.pixelColor(0, 0).r == 255 and image.pixelColor(0, 0).b == 0)
    Swag.require(image.pixelColor(1, 0).b == 255 and image.pixelColor(1, 0).r == 0)

    // The unit square of the image is mapped by the current transform.
    let transform = item.itemTransform()
    Swag.require(transform.m11 == 20 and transform.m22 == 10)
}

// A scanned stencil and a print-ready photograph reach the page from one file.
//
// The fixture carries a Group 4 facsimile image and a four-component JPEG, which are the two
// image encodings an office document most often hides behind: before they decoded, either one
// cost the whole page it appeared on.
#test
{
    var reader = expect Reader.open(guiTestFixturePath("synthetic-ccitt-cmyk.pdf"))
    Swag.require(reader.pageCount() == 1)
    var page = expect reader.loadPage(0)

    var fax:   maybe *const Image
    var photo: maybe *const Image
    for item in page.items where item.kind == .Image
    {
        let image = unwrap item.imageValue()
        if image.width == 64
        {
            fax = image
        }
        else if image.width == 48
        {
            photo = image
        }
    }

    Swag.require(fax != null and photo != null)
    Swag.require(fax.width == 64 and fax.height == 48)
    Swag.require(fax.pixelColor(0, 0).r == 255)
    Swag.require(fax.pixelColor(20, 10).r == 0)

    // The three bands are the colours the fixture was made from, so the ink complement and the
    // ink-to-screen conversion are both checked here rather than only inside the decoder.
    Swag.require(photo.width == 48 and photo.height == 32)
    let red = photo.pixelColor(8, 16)
    Swag.require(red.r > 200 and red.g < 60 and red.b < 60)
    let green = photo.pixelColor(24, 16)
    Swag.require(green.g > 200 and green.r < 60 and green.b < 60)
    let blue = photo.pixelColor(40, 16)
    Swag.require(blue.b > 200 and blue.r < 60 and blue.g < 60)

    let rendered = expect page.render({scale: 1})
    Swag.require(rendered.isValid())
}

// A JPEG and its soft mask retain their color channels and row order when composed.
#test
{
    const Width  = 7
    const Height = 2
    var pixels: [Width * Height * 3] u8
    var mask:   [Width * Height] u8
    for index in mask.count
    {
        pixels[index * 3]     = index < Width ? 200 : 20
        pixels[index * 3 + 1] = 40
        pixels[index * 3 + 2] = index < Width ? 10 : 180
        mask[index]           = cast(u8, index * 17)
    }

    let source  = Image.create(Width, Height, .RGB8, pixels)
    let encoded = expect source.encode("photo.jpg")
    let bytes   = encoded.toArray()
    let jpeg    = expect Image.decode("photo.jpg", bytes.toSlice())

    var extra: Array!{u8}
    addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 7 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /SMask 6 0 R", bytes.toSlice())
    addStreamObject(ref extra, 6, "/Type /XObject /Subtype /Image /Width 7 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8", mask)
    let content  = "q 10 0 0 10 0 0 cm /Im0 Do Q"
    let pdf      = singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice())
    let document = expect Document.decode(pdf.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGBA8 and image.width == Width and image.height == Height)
    for y in Height
    {
        for x in Width
        {
            let color = jpeg.pixelColor(x, y)
            let alpha = mask[y * Width + x]
            Swag.require(image.pixelColor(x, y) == Color.fromArgb(alpha, color.r, color.g, color.b))
        }
    }
}

// A truncated JBIG2 stream is reported instead of producing a wrong picture.
#test
{
    var extra: Array!{u8}
    addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /JBIG2Decode", [0_u8, 0])

    let content = "q 10 0 0 10 0 0 cm /Im0 Do Q"
    let bytes   = singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice())
    requireError(try Document.decode(bytes.toSlice()))
}

// The writer stores a gray picture with one component and keeps transparency as a soft mask.
#test
{
    let gray: [12] u8 = [10, 10, 10, 40, 40, 40, 90, 90, 90, 200, 200, 200]
    var document      = Document.create()
    var page          = Page.create(200, 100)
    page.addImage(Image.create(2, 2, .RGB8, gray), 10, 10, 40, 40)
    document.addPage(#move page)

    let bytes = expect document.encode()
    let text  = cast(string, bytes.toSlice())
    Swag.require(Utf8.indexOf(text, "/DeviceGray") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(text, "/SMask") == Swag.U64.Max)

    let decoded = expect Document.decode(bytes.toSlice())
    let image   = unwrap onlyItem(decoded.pages[0], .Image).imageValue()
    Swag.require(image.width == 2 and image.height == 2)
    Swag.require(image.pixelColor(0, 1).r == 10 and image.pixelColor(0, 1).g == 10)
    Swag.require(image.pixelColor(1, 0).r == 200 and image.pixelColor(1, 1).r == 40)
}

#test
{
    let rgba: [16] u8 = [255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 0, 255, 255, 0, 255]
    var document      = Document.create()
    var page          = Page.create(200, 100)
    page.addImage(Image.create(2, 2, .RGBA8, rgba), 10, 10, 40, 40)
    document.addPage(#move page)

    let bytes = expect document.encode()
    Swag.require(Utf8.indexOf(cast(string, bytes.toSlice()), "/SMask") != Swag.U64.Max)

    var decoded = expect Document.decode(bytes.toSlice())
    let image   = unwrap onlyItem(decoded.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGBA8)

    // Every pixel keeps its own coverage through the writer and the reader.
    Swag.require(image.pixelColor(0, 0).a == 0 and image.pixelColor(1, 0).a == 255)
    Swag.require(image.pixelColor(0, 1).a == 255 and image.pixelColor(1, 1).a == 128)

    // A partly transparent picture also reaches the rasterizer.
    let rendered = expect decoded.editPage(0).render({scale: 1})
    Swag.require(rendered.isValid() and rendered.width == 200)
}

// Late alpha survives both packed blocks and the final uneven row.
#test
{
    const Width  = 11
    const Height = 4
    for transparent in [17, 43]
    {
        var image = Image.create(Width, Height, .BGRA8)
        for pixel in Width * Height
        {
            let start = pixel * 4
            image.pixels[start]     = cast(u8, 29 + pixel)
            image.pixels[start + 1] = cast(u8, 143 - pixel)
            image.pixels[start + 2] = cast(u8, 2 * pixel)
            image.pixels[start + 3] = pixel == transparent ? 128 : 255
        }

        var page = Page.create(Width, Height)
        page.addImage(image, 0, 0, Width, Height)
        var document = Document.create()
        document.addPage(#move page)
        let bytes   = expect document.encode()
        let decoded = expect Document.decode(bytes.toSlice())
        let output  = unwrap onlyItem(decoded.pages[0], .Image).imageValue()
        Swag.require(output.pixelFormat == .RGBA8)
        for y in Height
        {
            for x in Width
            {
                let column = cast(s32, x)
                let row    = cast(s32, y)
                Swag.require(output.pixelColor(column, row) == image.pixelColor(column, row))
            }
        }
    }
}

// A smooth gray image and its alpha mask can each use the PNG Sub predictor.
#test
{
    const Width  = 513
    const Height = 513
    var source = Image.create(Width, Height, .GrayAlpha8)
    for y in Height
    {
        for x in Width
        {
            let offset = (y * Width + x) * 2
            source.pixels[offset]     = cast(u8, (x / 2 + y / 3) & 255)
            source.pixels[offset + 1] = cast(u8, (128 + x / 6 + y / 7) & 255)
        }
    }

    var page = Page.create(128, 128)
    page.addImage(source, 0, 0, 128, 128)
    var document = Document.create()
    document.addPage(#move page)
    let bytes = expect document.encode()
    let text  = String.from(cast(string, bytes.toSlice()))
    const Filter = "/DecodeParms << /Predictor 15 /Colors 1 /Columns 513 >>"
    let first = text.indexOf(Filter)
    Swag.require(first != Swag.U64.Max)
    Swag.require(text.indexOf(Filter, first + Filter.count) != Swag.U64.Max)

    let decoded = expect Document.decode(bytes.toSlice())
    let output  = unwrap decoded.pages[0].items[0].imageValue()
    for y in Height
    {
        for x in Width
        {
            Swag.require(output.pixelColor(x, y) == source.pixelColor(x, y))
        }
    }
}

// An authored image with vertical correlation selects Up rows and keeps its exact colors.
#[Swag.TestTag("stress")]
#test
{
    const Width    = 769
    const Height   = 1031
    const RowBytes = Width * 3
    var columns: [RowBytes] u8
    var random = 0x254A75F1_u32
    for i in columns.count
    {
        random     = (random * #wrap 1664525_u32) + #wrap 1013904223_u32
        columns[i] = cast(u8, random >> 24)
    }

    var source = Image.create(Width, Height, .RGB8)
    for y in Height
    {
        for column in RowBytes
        {
            source.pixels[y * RowBytes + column] = cast(u8, (columns[column] + y * (1 + column % 3 * 2)) & 255)
        }
    }

    var document = Document.create()
    var page     = Page.create(64, 64)
    page.addImage(source, 0, 0, 64, 64)
    document.addPage(#move page)
    let encoded = expect document.encode()
    let decoded = expect Document.decode(encoded.toSlice())
    let item    = onlyItem(decoded.pages[0], .Image)
    let stream  = item.image.encoded()
    Swag.require(stream.predictor == 15 and stream.channels == 3 and stream.bits == 8)
    var zlib: Compress.ZLib
    let rows = expect zlib.decompress(stream.bytes.toSlice())
    Swag.require(rows.count == Height * (RowBytes + 1))
    for y in Height
    {
        Swag.require(rows[y * (RowBytes + 1)] == 2)
    }

    let samples = unwrap item.imageValue()
    Swag.require(samples.pixelFormat == .RGB8)
    Swag.require(Slice.equals(source.pixels.toSlice(), samples.pixels.toSlice()))
}

// A cached bitmap stays alive in both pages after the reader releases its own reference.
#test
{
    let file = Testing.tempFilePath("pdf-shared-image-", ".pdf")
    defer discard catch File.delete(file)
    let source = imageDocument("/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8",
                               [19_u8, 28, 240, 107, 80, 17])
    expect source.save(file)

    func laterPage(path: string)->Page
    {
        var reader = expect Reader.open(path)
        let first  = expect reader.loadPage(0)
        var second = #move expect reader.loadPage(0)
        Swag.require(first.items.count == 1 and second.items.count == 1)
        Swag.require(first.items[0].imageValue() == second.items[0].imageValue())
        return #move second
    }

    let page   = laterPage(file)
    let pixels = unwrap page.items[0].imageValue()
    Swag.require(pixels.pixelColor(0, 0) == Color.fromRgb(19, 28, 240))
}

// Editing coverage separates one page's image from any other owners.
#test
{
    var image  = Image.create(1, 1, .RGBA8, [9_u8, 17, 92, 255])
    var first  = #move ImageReference.create(#move image)
    let other  = first
    let target = first.edit()
    target.pixels[3] = 64
    Swag.require(first.value()!.pixelColor(0, 0).a == 64)
    Swag.require(other.value()!.pixelColor(0, 0).a == 255)
}

// An unmasked DeviceRGB JPEG survives load and save with its compressed samples intact.
#test
{
    let file    = guiTestFixturePath("pdfbox-jpeg-rgb.pdf")
    let loaded  = expect Document.load(file)
    let encoded = expect loaded.encode()
    let saved   = expect Document.decode(encoded.toSlice())
    var found   = false
    for item, index in loaded.pages[0].items where item.kind == .Image
    {
        let before = item.image.encoded().bytes.toSlice()
        if not before.count
        {
            continue
        }

        found = true
        let after = saved.pages[0].items[index].image.encoded().bytes.toSlice()
        Swag.require(Slice.equals(before, after))

        var changed  = item.image
        let editable = changed.edit()
        Swag.require(editable.isValid() and not changed.encoded().bytes.count)
        Swag.require(item.image.encoded().bytes.toSlice().count == before.count)

        let pixels = unwrap item.imageValue()
        for range in [{ranges: "1 0 1 0 1 0", bits: 7_u8}, {ranges: "1 0 0 1 1 0", bits: 5_u8}]
        {
            let dictionary = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Decode [%] /Interpolate true", pixels.width, pixels.height, range.ranges)
            let custom     = imageDocument(dictionary.toString(), before)
            let inverted   = unwrap onlyItem(custom.pages[0], .Image).imageValue()
            let preserved  = custom.pages[0].items[0].image.encoded()
            Swag.require(Slice.equals(before, preserved.bytes.toSlice()))
            Swag.require(preserved.invertedSamples == range.bits and preserved.interpolate)

            let rewritten  = expect custom.encode()
            let reopened   = expect Document.decode(rewritten.toSlice())
            let savedImage = reopened.pages[0].items[0].image
            Swag.require(Slice.equals(before, savedImage.encoded().bytes.toSlice()))
            Swag.require(savedImage.encoded().invertedSamples == range.bits and savedImage.encoded().interpolate)
            Swag.require(Slice.equals(inverted.pixels.toSlice(), savedImage.value()!.pixels.toSlice()))
        }
    }

    Swag.require(found)
}

// A one-component progressive JPEG retains both its samples and its PDF color space.
#test
{
    let bytes = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    const Dictionary = "/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode"
    let source  = imageDocument(Dictionary, bytes.toSlice())
    let encoded = expect source.encode()
    let saved   = expect Document.decode(encoded.toSlice())
    let image   = saved.pages[0].items[0].image
    Swag.require(image.encoded().channels == 1)
    Swag.require(Slice.equals(bytes.toSlice(), image.encoded().bytes.toSlice()))
}

// DeviceCMYK DCT images apply the PDF ranges to the encoded samples before composing the inks.
#test
{
    let jpeg = expect File.readAllBytes(guiTestFixturePath("cmyk-subsampled-11x13.jpg"))
    const Dictionary = "/Type /XObject /Subtype /Image /Width 11 /Height 13 /ColorSpace /DeviceCMYK /BitsPerComponent 8 /Filter /DCTDecode"
    let direct = imageDocument(Dictionary, jpeg.toSlice())
    let first  = direct.pages[0].items[0].image
    Swag.require(first.value()!.pixelColor(10, 12) == Color.fromRgb(189, 141, 92))
    Swag.require(first.encoded().channels == 4 and Slice.equals(first.encoded().bytes.toSlice(), jpeg.toSlice()))
    let saved = expect direct.encode()
    let read  = expect Document.decode(saved.toSlice())
    Swag.require(read.pages[0].items[0].imageValue()!.pixelColor(10, 12) == Color.fromRgb(189, 141, 92))

    var inverted = String.from(Dictionary)
    inverted += " /Decode [1 0 1 0 1 0 1 0]"
    let reversed = imageDocument(inverted.toString(), jpeg.toSlice())
    let second   = reversed.pages[0].items[0].image
    Swag.require(second.value()!.pixelColor(10, 12) == Color.fromRgb(4, 16, 27))
    Swag.require(second.encoded().invertedSamples == 15)
    Swag.require(Slice.equals(second.encoded().bytes.toSlice(), jpeg.toSlice()))

    // Identical source bytes with different ink directions must stay distinct in the writer.
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Dictionary, jpeg.toSlice())
    addStreamObject(ref objects, 6, inverted.toString(), jpeg.toSlice())
    let content        = "q 11 0 0 13 0 0 cm /A Do Q q 11 0 0 13 12 0 cm /B Do Q"
    let combinedSource = singlePagePdf("/XObject << /A 5 0 R /B 6 0 R >>", cast([..] const u8, content), objects.toSlice())
    let combined       = expect Document.decode(combinedSource.toSlice())
    let combinedBytes  = expect combined.encode()
    let combinedRead   = expect Document.decode(combinedBytes.toSlice())
    let forwardImage   = combinedRead.pages[0].items[0].image
    let reverseImage   = combinedRead.pages[0].items[1].image
    Swag.require(Slice.equals(forwardImage.encoded().bytes.toSlice(), reverseImage.encoded().bytes.toSlice()))
    Swag.require(forwardImage.encoded().invertedSamples == 0 and reverseImage.encoded().invertedSamples == 15)
    Swag.require(forwardImage.value()!.pixelColor(10, 12) == Color.fromRgb(189, 141, 92))
    Swag.require(reverseImage.value()!.pixelColor(10, 12) == Color.fromRgb(4, 16, 27))
}

// Large authored image and mask streams keep their bytes and offsets through a deferred save.
#test
{
    const Side = 257
    var image = Image.create(Side, Side, .BGRA8)
    var noise = 0xD5F12109_u32
    for i in image.pixels.count
    {
        noise = (noise * #wrap 1664525_u32) + #wrap 1013904223_u32
        image.pixels[i] = cast(u8, noise >> 24)
    }

    var document = Document.create()
    for i in 2
    {
        image.pixels[0] = cast(u8, i)
        var page = Page.create(Side, Side)
        page.addImage(image, 0, 0, Side, Side)
        document.addPage(#move page)
    }

    let path = Testing.tempFilePath("pdf-owned-image-streams-", ".pdf")
    defer discard catch File.delete(path)
    let encoded = expect document.encode()
    expect document.save(path)
    let saved = expect File.readAllBytes(path)
    Swag.require(Slice.equals(encoded.toSlice(), saved.toSlice()))
    let reopened = expect Document.decode(saved.toSlice())
    Swag.require(reopened.pages.count == 2)
    for page, index in reopened.pages
    {
        let item     = onlyItem(page, .Image)
        let source   = onlyItem(document.pages[index], .Image)
        let expected = unwrap source.imageValue()
        let actual   = unwrap item.imageValue()
        for y in Side
        {
            for x in Side
            {
                let column = cast(s32, x)
                let row    = cast(s32, y)
                Swag.require(expected.pixelColor(column, row) == actual.pixelColor(column, row))
            }
        }
    }
}

// A saved image stream can span several deferred chunks with a single PDF length.
#[Swag.TestTag("stress")]
#test
{
    const Width  = 1001
    const Height = 1451
    var image = Image.create(Width, Height, .RGBA8)
    var noise = 0x7AC4095F_u32
    for i in image.pixels.count
    {
        noise = (noise * #wrap 1664525_u32) + #wrap 1013904223_u32
        image.pixels[i] = cast(u8, noise >> 24)
    }

    var first = Page.create(100, 100)
    first.addImage(image, 0, 0, 100, 100)
    var last = Page.create(100, 100)
    last.addText("Final page", 10, 10, 12)
    var document = Document.create()
    document.addPage(#move first)
    document.addPage(#move last)
    let encoded = expect document.encode()
    let path    = Testing.tempFilePath("pdf-chunked-image-", ".pdf")
    defer discard catch File.delete(path)
    expect document.save(path)
    let saved = expect File.readAllBytes(path)
    Swag.require(Slice.equals(saved.toSlice(), encoded.toSlice()))

    let reopened = expect Document.decode(saved.toSlice())
    Swag.require(reopened.pages.count == 2)
    Swag.require(onlyItem(reopened.pages[1], .Text).text == "Final page")
    let output = unwrap onlyItem(reopened.pages[0], .Image).imageValue()
    Swag.require(output.pixelFormat == .RGBA8)
    Swag.require(Slice.equals(output.pixels.toSlice(), image.pixels.toSlice()))
}

// A Flate predictor keeps its parameters, image samples and interpolation request.
#test
{
    var rows: [17 * 16] u8
    for y in 16
    {
        let row = cast(u64, y) * 17
        rows[row]     = 1
        rows[row + 1] = 64
        for x in 2 until 17
        {
            rows[row + cast(u64, x)] = 5
        }
    }

    var zlib: Compress.ZLib
    let bytes = expect zlib.compress(rows)
    const Dictionary = "/Type /XObject /Subtype /Image /Width 16 /Height 16 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode /DecodeParms << /Predictor 15 /Columns 16 >> /Interpolate true"
    let source  = imageDocument(Dictionary, bytes.toSlice())
    let encoded = expect source.encode()
    let saved   = expect Document.decode(encoded.toSlice())
    let image   = saved.pages[0].items[0].image
    let stream  = image.encoded()
    Swag.require(stream.filter == .Flate and
                 stream.channels == 1 and
                 stream.predictor == 15 and
                 stream.interpolate)
    Swag.require(Slice.equals(bytes.toSlice(), stream.bytes.toSlice()))
    Swag.require(image.value()!.pixelColor(15, 15) == Color.fromRgb(139, 139, 139))
}

// Authored color palettes use their natural bit depth and restart packing on every row.
#test
{
    const Width  = 17
    const Height = 11
    const Cases: [4] struct { colors: u32, bits: u8 } = [{2, 1}, {4, 2}, {16, 4}, {17, 8}]
    for entry in Cases
    {
        var image = Image.create(Width, Height, .BGRA8)
        for y in Height
        {
            for x in Width
            {
                let color = cast(u8, (x + y * 3) % entry.colors)
                let i     = (y * Width + x) * 4
                image.pixels[i + 0] = 200 - color
                image.pixels[i + 1] = 100 + color * 3
                image.pixels[i + 2] = color
                image.pixels[i + 3] = 255
            }
        }

        var document = Document.create()
        var page     = Page.create(Width, Height)
        page.addImage(image, 0, 0, Width, Height)
        document.addPage(#move page)
        let encoded = expect document.encode()
        let saved   = expect Document.decode(encoded.toSlice())
        let item    = onlyItem(saved.pages[0], .Image)
        let stream  = item.image.encoded()
        let raster  = unwrap item.imageValue()
        Swag.require(stream.paletteChannels == 3 and stream.palette.count == entry.colors * 3)
        Swag.require(stream.bits == entry.bits and stream.channels == 1)
        for y in Height
        {
            for x in Width
            {
                let px = cast(s32, x)
                let py = cast(s32, y)
                Swag.require(raster.pixelColor(px, py) == image.pixelColor(px, py))
            }
        }
    }
}

// Indexed Flate retains packed rows and palettes, including different palettes for the same samples.
#test
{
    var rows: [5 * 16] u8
    for y in 16
    {
        let row = y * 5
        rows[row + 1] = 0x01
        rows[row + 2] = 0x20
        rows[row + 3] = 0x12
    }

    var zlib: Compress.ZLib
    let packed = expect zlib.compress(rows)
    const ImageDictionary = "/Type /XObject /Subtype /Image /Width 7 /Height 16 /BitsPerComponent 4 /Filter /FlateDecode /DecodeParms << /Predictor 15 /Columns 7 /BitsPerComponent 4 >> /Interpolate true "
    const FirstPalette    = "/ColorSpace [/Indexed /DeviceRGB 2 <FF0000 00FF00 0000FF>]"
    const SecondPalette   = "/ColorSpace [/Indexed /DeviceRGB 2 8 0 R]"
    var extra: Array!{u8}
    addStreamObject(ref extra, 5, Format.toString("% %", ImageDictionary, FirstPalette).toString(), packed.toSlice())
    addStreamObject(ref extra, 6, Format.toString("% %", ImageDictionary, SecondPalette).toString(), packed.toSlice())
    addStreamObject(ref extra, 7, Format.toString("% %", ImageDictionary, FirstPalette).toString(), packed.toSlice())
    addStreamObject(ref extra, 8, "", [0_u8, 0, 255, 255, 0, 0, 0, 255, 0])
    let commands = "q 7 0 0 16 0 0 cm /Im0 Do Q q 7 0 0 16 7 0 cm /Im1 Do Q q 7 0 0 16 14 0 cm /Im2 Do Q"
    let fixture  = singlePagePdf("/XObject << /Im0 5 0 R /Im1 6 0 R /Im2 7 0 R >>", cast([..] const u8, commands), extra.toSlice())
    let source   = expect Document.decode(fixture.toSlice())
    let encoded  = expect source.encode()
    let saved    = expect Document.decode(encoded.toSlice())
    let items    = saved.pages[0].items
    Swag.require(items.count == 3)
    for item in items
    {
        let stream = item.image.encoded()
        Swag.require(stream.filter == .Flate and
                     stream.bits == 4 and
                     stream.channels == 1 and
                     stream.paletteChannels == 3)
        Swag.require(stream.predictor == 15 and stream.interpolate)
        Swag.require(Slice.equals(stream.bytes.toSlice(), packed.toSlice()))
    }

    let first  = unwrap items[0].imageValue()
    let second = unwrap items[1].imageValue()
    let third  = unwrap items[2].imageValue()
    Swag.require(first == third and first != second)
    Swag.require(first.pixelColor(0, 0) == Color.fromRgb(255, 0, 0))
    Swag.require(first.pixelColor(2, 0) == Color.fromRgb(0, 0, 255))
    Swag.require(second.pixelColor(0, 0) == Color.fromRgb(0, 0, 255))
    Swag.require(second.pixelColor(2, 0) == Color.fromRgb(0, 255, 0))
}

// An owned stream can go straight to a file without changing offsets or bytes.
#test
{
    var samples: Array!{u8}
    samples.resize(512 * 256)
    var state = 42_u32
    for index in 65536
    {
        state = cast(u32, (cast(u64, state) * 1_664_525_u64 + 1_013_904_223_u64) & 0xFFFF_FFFF_u64)
        samples[index] = cast(u8, state >> 24)
    }

    var zlib: Compress.ZLib
    let packed = expect zlib.compress(samples.toSlice())
    const Dictionary = "/Type /XObject /Subtype /Image /Width 512 /Height 256 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode"
    var document = imageDocument(Dictionary, packed.toSlice())
    let stream   = document.pages[0].items[0].image.encoded().bytes.toSlice()
    Swag.require(stream.count >= 65536 and Slice.equals(stream, packed.toSlice()))

    let path = Testing.tempFilePath("pdf-retained-image-", ".pdf")
    defer discard catch File.delete(path)
    let encoded = expect document.encode()
    expect document.save(path)
    let saved = expect File.readAllBytes(path)
    Swag.require(Slice.equals(encoded.toSlice(), saved.toSlice()))

    // An encoding error must leave the existing destination intact.
    var later = Page.create(32, 32)
    later.addText("\u0416", 2, 2, 8)
    document.addPage(#move later)
    requireError(try document.save(path), Core.Errors.UnsupportedFormatError)
    let surviving = expect File.readAllBytes(path)
    Swag.require(Slice.equals(encoded.toSlice(), surviving.toSlice()))
}

// Identical compressed bytes under different image dimensions are distinct objects.
#test
{
    var samples: [256] u8
    for i in samples.count
    {
        samples[i] = 128
    }

    var zlib:  Compress.ZLib
    let bytes = expect zlib.compress(samples)
    var extra: Array!{u8}
    addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 16 /Height 16 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode", bytes.toSlice())
    addStreamObject(ref extra, 6, "/Type /XObject /Subtype /Image /Width 8 /Height 32 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode", bytes.toSlice())
    let commands = "q 5 0 0 5 0 0 cm /Im0 Do Q q 5 0 0 5 5 0 cm /Im1 Do Q"
    let fixture  = singlePagePdf("/XObject << /Im0 5 0 R /Im1 6 0 R >>", cast([..] const u8, commands), extra.toSlice())
    let source   = expect Document.decode(fixture.toSlice())
    let encoded  = expect source.encode()
    let saved    = expect Document.decode(encoded.toSlice())
    let first    = unwrap saved.pages[0].items[0].imageValue()
    let second   = unwrap saved.pages[0].items[1].imageValue()
    Swag.require(first.width == 16 and first.height == 16)
    Swag.require(second.width == 8 and second.height == 32)
}

// A fax image retains its bit polarity, row parameter and end-of-block flag through save.
#test
{
    let bytes = expect File.readAllBytes(guiTestFixturePath("pdf.ccitt-g4.bin"))
    for height in [48, 60]
    {
        let rows       = height == 48 ? " /Rows 48" : ""
        let dictionary = Format.toString("/Type /XObject /Subtype /Image /Width 64 /Height % /ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /CCITTFaxDecode /DecodeParms << /K -1 /Columns 64% /BlackIs1 true /EndOfBlock false >>", height, rows)
        let source     = imageDocument(dictionary.toString(), bytes.toSlice())
        let encoded    = expect source.encode()
        let saved      = expect Document.decode(encoded.toSlice())
        let image      = saved.pages[0].items[0].image
        let stream     = image.encoded()
        Swag.require(image.value()!.height == height)
        Swag.require(stream.filter == .Ccitt and stream.bits == 1 and stream.channels == 1)
        Swag.require(stream.fax.k == -1 and stream.fax.rows == (height == 48 ? 48 : -1))
        Swag.require(stream.fax.blackIs1 and not stream.fax.endOfBlock)
        Swag.require(Slice.equals(stream.bytes.toSlice(), bytes.toSlice()))
    }
}

// The same image can appear below two different page resource dictionaries.
#test
{
    let source   = Image.create(1, 1, .RGB8, [12_u8, 36, 249])
    var document = Document.create()
    for pageIndex in 2
    {
        var page = Page.create(20, 20)
        page.addImage(source, cast(f32, pageIndex), 0, 10, 10)
        document.addPage(#move page)
    }

    let bytes   = expect document.encode()
    let decoded = expect Document.decode(bytes.toSlice())
    let first   = unwrap decoded.pages[0].items[0].imageValue()
    let second  = unwrap decoded.pages[1].items[0].imageValue()
    Swag.require(first == second)
    Swag.require(second.pixelColor(0, 0) == Color.fromRgb(12, 36, 249))
}

// An image that names a color space can resolve to a different model on each page.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "%PDF-1.7\n"))
    addObject(ref bytes, 1, "<< /Type /Catalog /Pages 2 0 R >>")
    addObject(ref bytes, 2, "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>")
    addObject(ref bytes, 3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 20 20] /Resources << /ColorSpace << /Shared /DeviceGray >> /XObject << /Im 6 0 R >> >> /Contents 5 0 R >>")
    addObject(ref bytes, 4, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 20 20] /Resources << /ColorSpace << /Shared /DeviceRGB >> /XObject << /Im 6 0 R >> >> /Contents 5 0 R >>")
    addStreamObject(ref bytes, 5, "", cast([..] const u8, "q 10 0 0 10 0 0 cm /Im Do Q"))
    addStreamObject(ref bytes, 6, "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /Shared /BitsPerComponent 8", [52_u8, 69, 101])
    bytes.add(cast([..] const u8, "trailer\n<< /Root 1 0 R >>\n%%EOF\n"))

    let document = expect Document.decode(bytes.toSlice())
    let gray     = unwrap document.pages[0].items[0].imageValue()
    let rgb      = unwrap document.pages[1].items[0].imageValue()
    Swag.require(gray.pixelColor(0, 0) == Color.fromRgb(52, 52, 52))
    Swag.require(rgb.pixelColor(0, 0) == Color.fromRgb(52, 69, 101))
}

// A placement of any size draws, although no copy of the image could be made at that size.
#test
{
    for matrix in ["99999999999999999999 0 0 99999999999999999999 0 0", "3e9 0 0 6e9 -1e9 -1e9", "9e9 9e9 -9e9 9e9 0 0", "4294967296 0 0 4294967296 0 0"]
    {
        var extra: Array!{u8}
        addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Interpolate true", [0_u8, 85, 170, 255])
        let content  = Format.toString("q % cm /Im0 Do Q", matrix)
        var document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content.toString()), extra.toSlice()).toSlice())
        let image    = expect document.editPage(0).render({scale: 1})
        Swag.require(image.width == 200 and image.height == 100)
    }
}
