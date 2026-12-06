#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// The tint function clamps its input and output while the image key uses stored samples.
#test
{
    const Samples: [6] u8 = [0x07, 0xF0, 0xFC, 0xF0, 0x07, 0xF9]
    const Function        = "<< /FunctionType 2 /Domain [0.2 0.8] /Range [0 0.8 0 1 0 1] /C0 [1 0.93 0.87] /C1 [0.04 0.49 0.25] /N 1.5 >>"
    const Dictionary      = "/Type /XObject /Subtype /Image /ColorSpace /Spot /Width 5 /Height 2 /BitsPerComponent 4 /Decode [0.9 0.1] /Mask [3 7]"
    const Content         = "q 5 0 0 2 0 0 cm /Im Do Q"
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Dictionary, Samples)
    let resources = Format.toString("/XObject << /Im 5 0 R >> /ColorSpace << /Spot [/Separation /SpotGreen /DeviceRGB %] >>", Function)
    let bytes     = singlePagePdf(resources.toString(), cast([..] const u8, Content), objects.toSlice(), "[0 0 5 2]")
    let document  = expect Document.decode(bytes.toSlice())
    let image     = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGBA8 and image.width == 5 and image.height == 2)
    Swag.require(image.pixelColor(0, 0) == Color.fromRgb(80, 157, 109))
    Swag.require(image.pixelColor(1, 0).a == 0)
    Swag.require(image.pixelColor(2, 0) == Color.fromRgb(204, 227, 208))
    Swag.require(image.pixelColor(4, 0) == Color.fromRgb(204, 227, 208))
    Swag.require(image.pixelColor(0, 1) == Color.fromRgb(204, 227, 208))
    Swag.require(image.pixelColor(1, 1) == Color.fromRgb(80, 157, 109))
    Swag.require(image.pixelColor(3, 1).a == 0)
}

// A sampled alternate color uses the stored image sample for its color key.
#test
{
    const Samples    = [0_u8, 64, 127, 192, 255]
    const Colors     = [255_u8, 0, 0, 0, 255, 0, 0, 0, 255]
    const Dictionary = "/Type /XObject /Subtype /Image /ColorSpace /Spot /Width 5 /Height 1 /BitsPerComponent 8 /Mask [64 64]"
    const Function   = "/FunctionType 0 /Domain [0 1] /Range [0 1 0 1 0 1] /Size [3] /BitsPerSample 8"
    const Resources  = "/XObject << /Im 5 0 R >> /ColorSpace << /Spot [/Separation /SpotRGB /DeviceRGB 6 0 R] >>"
    const Content    = "q 5 0 0 1 0 0 cm /Im Do Q"
    var zlib: Compress.ZLib
    let compressed = expect zlib.compress(Colors)
    for packed in [false, true]
    {
        var objects: Array!{u8}
        addStreamObject(ref objects, 5, Dictionary, Samples)
        if packed
        {
            addStreamObject(ref objects, 6, Format.toString("% /Filter /FlateDecode", Function).toString(), compressed.toSlice())
        }
        else
        {
            addStreamObject(ref objects, 6, Function, Colors)
        }

        let bytes    = singlePagePdf(Resources, cast([..] const u8, Content), objects.toSlice(), "[0 0 5 1]")
        let document = expect Document.decode(bytes.toSlice())
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        Swag.require(image.pixelColor(0, 0) == Color.fromRgb(255, 0, 0))
        Swag.require(image.pixelColor(1, 0).a == 0)
        Swag.require(image.pixelColor(2, 0) == Color.fromRgb(1, 254, 0))
        Swag.require(image.pixelColor(3, 0) == Color.fromRgb(0, 126, 129))
        Swag.require(image.pixelColor(4, 0) == Color.fromRgb(0, 0, 255))
    }
}

// Reversed Encode addresses twelve-bit table entries and Decode clips to Range.
#test
{
    const Samples    = [64_u8]
    const Colors     = [0x00_u8, 0x08, 0x00, 0xFF, 0xFF, 0xFF, 0x40, 0x00, 0x00]
    const Dictionary = "/Type /XObject /Subtype /Image /ColorSpace /Spot /Width 3 /Height 1 /BitsPerComponent 1"
    const Function   = "/FunctionType 0 /Domain [0 1] /Range [0.25 0.75 0 1 0.15 0.55] /Size [2] /BitsPerSample 12 /Encode [1 0] /Decode [0.2 0.8 0 1 0.1 0.6]"
    const Resources  = "/XObject << /Im 5 0 R >> /ColorSpace << /Spot [/Separation /SpotRGB /DeviceRGB 6 0 R] >>"
    const Content    = "q 3 0 0 1 0 0 cm /Im Do Q"
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Dictionary, Samples)
    addStreamObject(ref objects, 6, Function, Colors)
    let bytes    = singlePagePdf(Resources, cast([..] const u8, Content), objects.toSlice(), "[0 0 3 1]")
    let document = expect Document.decode(bytes.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelColor(0, 0) == Color.fromRgb(191, 64, 38))
    Swag.require(image.pixelColor(1, 0) == Color.fromRgb(64, 128, 140))
    Swag.require(image.pixelColor(2, 0) == image.pixelColor(0, 0))
}

// A DeviceGray alternate can produce a gray plane for either tint function.
#test
{
    const Samples    = [0_u8, 64, 127, 192, 255]
    const Dictionary = "/Type /XObject /Subtype /Image /ColorSpace /Spot /Width 5 /Height 1 /BitsPerComponent 8"
    const Resources  = "/XObject << /Im 5 0 R >> /ColorSpace << /Spot [/Separation /SpotGray /DeviceGray 6 0 R] >>"
    const Content    = "q 5 0 0 1 0 0 cm /Im Do Q"
    for sampled in [false, true]
    {
        var objects: Array!{u8}
        addStreamObject(ref objects, 5, Dictionary, Samples)
        if sampled
        {
            addStreamObject(ref objects,
                            6,
                            "/FunctionType 0 /Domain [0 1] /Range [0 1] /Size [3] /BitsPerSample 8",
                            [20_u8, 230, 110])
        }
        else
        {
            addObject(ref objects, 6, "<< /FunctionType 2 /Domain [0 1] /N 2 >>")
        }

        let bytes            = singlePagePdf(Resources, cast([..] const u8, Content), objects.toSlice(), "[0 0 5 1]")
        let document         = expect Document.decode(bytes.toSlice())
        let image            = unwrap onlyItem(document.pages[0], .Image).imageValue()
        let expected: [5] u8 = sampled ? [20, 125, 229, 169, 110] : [0, 16, 63, 145, 255]
        for value, index in expected
        {
            Swag.require(image.pixelColor(cast(s32, index), 0) == Color.fromRgb(value, value, value))
        }
    }
}

// A straight-line calculator maps the tint while the color key uses the source byte.
#test
{
    const Samples    = [0_u8, 64, 127, 192, 255]
    const Dictionary = "/Type /XObject /Subtype /Image /ColorSpace /Spot /Width 5 /Height 1 /BitsPerComponent 8 /Decode [1 0] /Mask [64 64]"
    const Function   = "/FunctionType 4 /Domain [0 1] /Range [0 1 0 1 0 1] /Filter /FlateDecode"
    const Resources  = "/XObject << /Im 5 0 R >> /ColorSpace << /Spot [/Separation /SpotRGB /DeviceRGB 6 0 R] >>"
    const Content    = "q 5 0 0 1 0 0 cm /Im Do Q"
    const Program    = "{dup 1 exch sub exch dup .5 mul .25 add exch .5 mul}"
    var zlib:    Compress.ZLib
    let compressed = expect zlib.compress(cast([..] const u8, Program))
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Dictionary, Samples)
    addStreamObject(ref objects, 6, Function, compressed.toSlice())
    let bytes    = singlePagePdf(Resources, cast([..] const u8, Content), objects.toSlice(), "[0 0 5 1]")
    let document = expect Document.decode(bytes.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelColor(0, 0) == Color.fromRgb(0, 191, 128))
    Swag.require(image.pixelColor(1, 0).a == 0)
    Swag.require(image.pixelColor(2, 0) == Color.fromRgb(127, 128, 64))
    Swag.require(image.pixelColor(3, 0) == Color.fromRgb(192, 95, 31))
    Swag.require(image.pixelColor(4, 0) == Color.fromRgb(255, 64, 0))
}

// A gray calculator clamps the input and output and discards invalid stack programs.
#test
{
    const Samples    = [0_u8, 64, 127, 192, 255]
    const Dictionary = "/Type /XObject /Subtype /Image /ColorSpace /Spot /Width 5 /Height 1 /BitsPerComponent 8"
    const Function   = "/FunctionType 4 /Domain [.25 .75] /Range [.25 .75]"
    const Resources  = "/XObject << /Im 5 0 R >> /ColorSpace << /Spot [/Separation /SpotGray /DeviceGray 6 0 R] >>"
    const Content    = "q 5 0 0 1 0 0 cm /Im Do Q"
    for valid in [true, false]
    {
        let program = valid ? "{ dup mul .25 add }" : "{ pop pop 1 }"
        var objects: Array!{u8}
        addStreamObject(ref objects, 5, Dictionary, Samples)
        addStreamObject(ref objects, 6, Function, cast([..] const u8, program))
        let bytes            = singlePagePdf(Resources, cast([..] const u8, Content), objects.toSlice(), "[0 0 5 1]")
        let document         = expect Document.decode(bytes.toSlice())
        let image            = unwrap onlyItem(document.pages[0], .Image).imageValue()
        let expected: [5] u8 = valid ? [80, 80, 127, 191, 191] : [255, 191, 128, 63, 0]
        for value, index in expected
        {
            Swag.require(image.pixelColor(cast(s32, index), 0) == Color.fromRgb(value, value, value))
        }
    }
}
