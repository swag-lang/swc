#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func checkWidePdfImage(image: Image, hasMask: bool)
{
    var page = Page.create(40, 20)
    page.addImage(image, 0, 0, 40, 20)
    var document = Document.create()
    document.addPage(#move page)
    let encoded = expect document.encode()
    let text    = cast(string, encoded.toSlice())
    Swag.require(Utf8.indexOf(text, "/BitsPerComponent 16 /Filter") != Swag.U64.Max)
    Swag.require((Utf8.indexOf(text, "/SMask ") != Swag.U64.Max) == hasMask)

    let decoded = expect Document.decode(encoded.toSlice())
    let actual  = unwrap decoded.pages[0].items[0].imageValue()
    Swag.require(actual.width == image.width and actual.height == image.height)
    for y in image.height
    {
        for x in image.width
        {
            Swag.require(actual.pixelColor(x, y) == image.pixelColor(x, y))
        }
    }
}

// Native words keep color and coverage at odd row widths.
#test
{
    const Width  = 11
    const Height = 3
    for format in [PixelFormat.Gray16, .RGB16, .GrayAlpha16, .RGBA16]
    {
        var image = Image.create(Width, Height, format)
        let words = cast([*] u16, image.pixels.storage())
        let step  = cast(s32, format.channels())
        for index in Width * Height * step
        {
            words[index] = cast #wrap(u16, 3487 * (index + 3))
        }

        checkWidePdfImage(image, format.hasAlpha())
    }
}

// Float luminance is normalized by Pixel, avoiding interpretation as byte-interleaved RGB.
#test
{
    let values: [10] u16 = [0x0000, 0x3C00, 0x3000, 0xB800, 0x3800, 0x3400, 0x3E00, 0x3A00, 0x0000, 0x3900]
    var image  = Image.create(5, 2, .GrayF16)
    let words  = cast([*] u16, image.pixels.storage())
    for i in values.count
    {
        words[i] = values[i]
    }

    checkWidePdfImage(image, false)
}

// Unassociating float colors before quantization keeps their value even at very low alpha.
#test
{
    const Coverage = 0.00005_f32
    var image  = Image.create(1, 1, .RGBAF32, alphaMode: .Premultiplied)
    let pixels = cast([*] f32, image.pixels.storage())
    pixels[0] = 0.5 * Coverage
    pixels[1] = 0.25 * Coverage
    pixels[2] = 0.75 * Coverage
    pixels[3] = Coverage
    checkWidePdfImage(image, true)
}

// Both planes of a smooth wide image use predictors with the native sample depth.
#[Swag.TestTag("stress")]
#test
{
    const Width  = 1001
    const Height = 1101
    var image = Image.create(Width, Height, .GrayAlpha16)
    let words = cast([*] u16, image.pixels.storage())
    for y in Height
    {
        let sourceRow = Height - y - 1
        for x in Width
        {
            let offset = (y * Width + x) * 2
            words[offset]     = cast #wrap(u16, (x / 3) * 281 + (sourceRow / 5) * 149)
            words[offset + 1] = cast #wrap(u16, (x / 7) * 613 + (sourceRow / 3) * 271)
        }
    }

    var page = Page.create(40, 20)
    page.addImage(image, 0, 0, 40, 20)
    var document = Document.create()
    document.addPage(#move page)
    let bytes = expect document.encode()
    let text  = String.from(cast(string, bytes.toSlice()))
    const Predictor = " /DecodeParms << /Predictor 15 /Colors 1 /Columns 1001 /BitsPerComponent 16 >>"
    let first = text.indexOf(Predictor)
    Swag.require(first != Swag.U64.Max)
    Swag.require(text.indexOf(Predictor, first + Predictor.count) != Swag.U64.Max)

    let decoded = expect Document.decode(bytes.toSlice())
    let actual  = unwrap decoded.pages[0].items[0].imageValue()
    Swag.require(actual.width == Width and actual.height == Height)
    for y in [0, 1, 21, 512, Height - 1]
    {
        for x in [0, 7, 8, 127, Width - 1]
        {
            Swag.require(actual.pixelColor(x, y) == image.pixelColor(x, y))
        }
    }
}
