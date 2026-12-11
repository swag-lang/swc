#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Lossless JPEG 2000 ramps also used in the Pixel image tests.
const Jp2Rgb8   = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAAAtanAyaAAAABZpaGRyAAAAAwAAABMAAwcHAAAAAAAPY29scgEAAAAAABAAAAETanAyY/9P/1EALwAAAAAAEwAAAAMAAAAAAAAAAAAAABMAAAADAAAAAAAAAAAAAwcBAQcBAQcBAf9SAAwAAAABAAEEBAAB/1wAB0BASEhQ/2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAAmAAB/5PfgKgH0o91SMZ8hdjnzutz07obpQM5C7TfgKgkOryx7Ib4PtRBamp+Y6EQuscBW7PfgLAi5TKtMVN7+V0mHh+6Svrk1gqMDJVXx9oHPwBYfaBALlmLHJR//38aa8faDT8AWPwBACPQthFUHxrgSzHwGMHcX8faCx9oJH4AgCFWtkIrFdNS8BaeM7//2Q=="
const Jp2Rgba8  = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABPanAyaAAAABZpaGRyAAAAAwAAAAcABAcHAAAAAAAPY29scgEAAAAAABAAAAAiY2RlZgAEAAAAAAABAAEAAAACAAIAAAADAAMAAQAAAAAAv2pwMmP/T/9RADIAAAAAAAcAAAADAAAAAAAAAAAAAAAHAAAAAwAAAAAAAAAAAAQHAQEHAQEHAQEHAQH/UgAMAAAAAQABBAQAAf9cAAdAQEhIUP9kACUAAUNyZWF0ZWQgYnkgT3BlbkpQRUcgdmVyc2lvbiAyLjUuNP+QAAoAAAAAAEEAAf+T34BIB6r9ZefLQhOvz7QkB6t/EpKwzWg/z7QkF/8nSoYLYdDHz7QgE8V4RH8pOxiAgICA/9k="
const Jp2Gray16 = "/0//UQApAAAAAAAFAAAAAwAAAAAAAAAAAAAABQAAAAMAAAAAAAAAAAABDwEB/1IADAAAAAEAAQQEAAH/XAAHQICIiJD/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAAAgAAH/k9/4kGgHzBmJi8vSNqpZ+s1tgP/Z"

private func jpxPage(properties: string, samples: [..] const u8, mask: [..] const u8 = cast([..] const u8, ""))->Array!{u8}
{
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, properties, samples)
    if mask.count
    {
        const Mask = "/Type /XObject /Subtype /Image /Width 5 /Height 3 /ColorSpace /DeviceGray /Filter /JPXDecode"
        addStreamObject(ref objects, 6, Mask, mask)
    }

    return singlePagePdf("/XObject << /Im 5 0 R >>", cast([..] const u8, "q 19 0 0 3 0 0 cm /Im Do Q"), objects.toSlice(), "[0 0 19 3]")
}

// The codec determines the sample precision. PDF Decode has no effect on a JPX image.
#test
{
    let encoded = expect Base64.decode(Jp2Rgb8)
    const Source = "/Type /XObject /Subtype /Image /Width 19 /Height 3 /ColorSpace /DeviceRGB /Filter /JPXDecode /Decode [1 0 1 0 1 0]"
    let bytes    = jpxPage(Source, encoded.toSlice())
    let document = expect Document.decode(bytes.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGB8)
    Swag.require(image.pixelColor(0, 0).argb == Color.fromArgb(255, 0, 43, 79).argb)
    Swag.require(image.pixelColor(0, 2).argb == Color.fromArgb(255, 38, 81, 117).argb)
    var page   = document.pages[0]
    let raster = expect page.render({})
    Swag.require(raster.pixelColor(0, 0).argb == image.pixelColor(0, 0).argb)

    let saved    = expect document.encode()
    let reopened = expect Document.decode(saved.toSlice())
    let decoded  = unwrap onlyItem(reopened.pages[0], .Image).imageValue()
    Swag.require(Slice.equals(image.pixels.toSlice(), decoded.pixels.toSlice()))
}

// Embedded alpha is used only when the image dictionary declares it.
#test
{
    let encoded = expect Base64.decode(Jp2Rgba8)
    for hasAlpha in [false, true]
    {
        const Plain = "/Type /XObject /Subtype /Image /Width 7 /Height 3 /Filter /JPXDecode"
        const Alpha = "/Type /XObject /Subtype /Image /Width 7 /Height 3 /Filter /JPXDecode /SMaskInData 1"
        let bytes    = jpxPage(hasAlpha ? Alpha : Plain, encoded.toSlice())
        let document = expect Document.decode(bytes.toSlice())
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        let bottom   = image.pixelColor(0, 2)
        Swag.require(bottom.r == 38 and bottom.g == 81 and bottom.b == 117)
        Swag.require(bottom.a == (hasAlpha ? 150 : 255))
    }
}

// Five independent JPX components feed the third output channel through the exact PDF tint program.
#test
{
    let encoded = expect File.readAllBytes(guiTestFixturePath("pdfjs-jpx-numcomps-device5.j2k"))
    var objects: Array!{u8}
    const ImageProperties    = "/Type /XObject /Subtype /Image /Width 32 /Height 32 /ColorSpace [/DeviceN [/A /B /C /D /E] /DeviceRGB 6 0 R] /Filter /JPXDecode"
    const FunctionProperties = "/FunctionType 4 /Domain [0 1 0 1 0 1 0 1 0 1] /Range [0 1 0 1 0 1]"
    addStreamObject(ref objects, 5, ImageProperties, encoded.toSlice())
    addStreamObject(ref objects, 6, FunctionProperties, cast([..] const u8, "{ exch pop exch pop }"))
    let bytes    = singlePagePdf("/XObject << /Im 5 0 R >>", cast([..] const u8, "q 32 0 0 32 0 0 cm /Im Do Q"), objects.toSlice(), "[0 0 32 32]")
    let document = expect Document.decode(bytes.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    let samples  = expect Jp2.decodeIndependentComponents(encoded.toSlice(), 32, 32, 5)
    Swag.require(image.pixelFormat == .RGB8)
    Swag.require(samples.count == 32 * 32 * 5)
    for i in 32 * 32
    {
        Swag.require(image.pixels[i * 3] == samples[i * 5] and
                     image.pixels[i * 3 + 1] == samples[i * 5 + 1] and
                     image.pixels[i * 3 + 2] == samples[i * 5 + 4])
    }

    let saved    = expect document.encode()
    let reopened = expect Document.decode(saved.toSlice())
    let readBack = unwrap onlyItem(reopened.pages[0], .Image).imageValue()
    Swag.require(Slice.equals(image.pixels.toSlice(), readBack.pixels.toSlice()))
}

// A separately declared soft mask can carry a raw, higher precision codestream.
#test
{
    let colors = expect Base64.decode(Jp2Rgb8)
    let alpha  = expect Base64.decode(Jp2Gray16)
    const Source = "/Type /XObject /Subtype /Image /Width 19 /Height 3 /Filter /JPXDecode /SMask 6 0 R"
    let bytes    = jpxPage(Source, colors.toSlice(), alpha.toSlice())
    let document = expect Document.decode(bytes.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGBA8)
    Swag.require(image.pixelColor(0, 0).a == 0)
    Swag.require(image.pixelColor(0, 2).a == 82)
    Swag.require(image.pixelColor(18, 0).a == 113)
}

#test
{
    let encoded = expect Base64.decode(Jp2Rgb8)
    const Source = "/Type /XObject /Subtype /Image /Width 20 /Height 3 /Filter /JPXDecode"
    let bytes = jpxPage(Source, encoded.toSlice())
    var error: Swag.Error
    discard catch Document.decode(bytes.toSlice()) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// JPEG 2000 mode 2 restores straight colors against the declared matte or black.
#test
{
    const Encoded = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABPanAyaAAAABZpaGRyAAAAAQAAAAIABAcHAAAAAAAPY29scgEAAAAAABAAAAAiY2RlZgAEAAAAAAABAAEAAAACAAIAAAADAAMAAQAAAAAAnmpwMmP/T/9RADIAAAAAAAIAAAABAAAAAAAAAAAAAAACAAAAAQAAAAAAAAAAAAQHAQEHAQEHAQEHAQH/UgAMAAAAAQAABAQAAf9cAARAQP9kACUAAUNyZWF0ZWQgYnkgT3BlbkpQRUcgdmVyc2lvbiAyLjUuNP+QAAoAAAAAACMAAf+T34AQDF/PtAwLFt/fgBAJP9+AEAxf/9k="
    let source = expect Base64.decode(Encoded)
    const Black = "/Type /XObject /Subtype /Image /Width 2 /Height 1 /Filter /JPXDecode /SMaskInData 2"
    const Green = "/Type /XObject /Subtype /Image /Width 2 /Height 1 /Filter /JPXDecode /SMaskInData 2 /Matte [0 1 0]"
    for properties in [Black, Green]
    {
        let bytes    = jpxPage(properties, source.toSlice())
        let document = expect Document.decode(bytes.toSlice())
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        let restored = image.pixelColor(0, 0)
        Swag.require(restored.a == 128 and restored.r == 255 and restored.b == 0)
        Swag.require(restored.g == (properties == Green ? 0 : 253))
        let transparent = image.pixelColor(1, 0)
        Swag.require(transparent.argb == Color.fromArgb(0, 255, 255, 255).argb)
    }
}

// Lossless CMYK ramps in a JP2 container, with an independent soft mask in the PDF.
#test
{
    const Encoded = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAAAtanAyaAAAABZpaGRyAAAABwAAAA0ABAcHAAAAAAAPY29scgEAAAAAAAwAAAHlanAyY/9P/1EAMgAAAAAADQAAAAcAAAAAAAAAAAAAAA0AAAAHAAAAAAAAAAAABAcBAQcBAQcBAQcBAf9SAAwAAAABAAIEBAAB/1wACkBASEhQSEhQ/2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAABZAAB/5PPtCQHnpMpQ6ScdQ/H1BAH5QoRjBnWX8fUEgmi8M+XXd4cf9+ASAe8WeV8CTDOdM/AIj7QmfmEAA4yrZ/+zZR7GGGlYbD5AwzaDDAKyLxq1MPPwB4fUET8wgAE7xFUaAsyEmx85ekKhiwUm4b6O5kdqMHzhZ+ATA+cMA/N5Oq/AfIRBw0VY+aSEI5i4U1/x9oPH2hMfgEADJHqUcUWnwsVBg++FFppCwsoz08A0qN/z8BKPtD4/ALABFz1P43Z6s843K2071m1m/9/FB8ykMKXRk73yuDoNDl/Eq441apLDplGhQvPwEY+0Mj8AkAX3C5mnHCyKdbIB6NR34psXx/xapO+4VIo7RsRvxKto2FYR6dGjsPqBJ+APH4AYB/5mTMLbEGwgFR/H4pvz8A+PtDI/AIAGZIyZbDYYfpt1C7CzTWkGoI9Xizwx+JnpZU3GDed/Pno0J//2Q=="
    let sample = expect Base64.decode(Encoded)
    let inks   = expect Jp2.decodeCmykSamples(sample.toSlice(), 13, 7)
    Swag.require(inks.count == 13 * 7 * 4)
    Swag.require(Hash.Crc32.compute(inks.toSlice()) == 0xB58EF47C)

    var coverage: [13 * 7] u8
    for y in 7_u32
    {
        for x in 13_u32
        {
            coverage[y * 13 + x] = cast(u8, (17 * x + 19 * y) & 255)
        }
    }

    const Source = "/Type /XObject /Subtype /Image /Width 13 /Height 7 /ColorSpace /DeviceCMYK /Filter /JPXDecode /SMask 6 0 R"
    const Mask   = "/Type /XObject /Subtype /Image /Width 13 /Height 7 /ColorSpace /DeviceGray /BitsPerComponent 8"
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Source, sample.toSlice())
    addStreamObject(ref objects, 6, Mask, coverage)
    let bytes    = singlePagePdf("/XObject << /Im 5 0 R >>", cast([..] const u8, "q 13 0 0 7 0 0 cm /Im Do Q"), objects.toSlice(), "[0 0 13 7]")
    let document = expect Document.decode(bytes.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGBA8)
    for y in 7_u32
    {
        for x in 13_u32
        {
            let c     = (55 * x + 33 * y) & 255
            let m     = (69 * x + 18 * y) & 255
            let ink   = (2 * x + 81 * y) & 255
            let k     = (37 * x + 23 * y) & 255
            let pixel = image.pixelColor(cast(s32, x), cast(s32, y))
            Swag.require(pixel.r == 255 - Math.min(255_u32, c + k))
            Swag.require(pixel.g == 255 - Math.min(255_u32, m + k))
            Swag.require(pixel.b == 255 - Math.min(255_u32, ink + k))
            Swag.require(pixel.a == coverage[y * 13 + x])
        }
    }
}

// Two DeviceN colorants occupy separate grids and have no opacity component.
#test
{
    const Source = "/0//UQAsAAAAAAAJAAAABwAAAAEAAAABAAAACQAAAAcAAAAAAAAAAAACBwEBBwIB/1IADAAAAAEAAQQEAAH/XAAHQEBISFD/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjP/kAAKAAAAAABCAAH/k8+0NAdI5g1N/YqR/luACyfH1A4HMhsqCwe/wHwhwfOEAAlmfwen4dfAfCFB84MACU4HmN//2Q=="
    const ImageProperties    = "/Type /XObject /Subtype /Image /Width 8 /Height 6 /ColorSpace [/DeviceN [/A /B] /DeviceRGB 6 0 R] /Filter /JPXDecode"
    const FunctionProperties = "/FunctionType 4 /Domain [0 1 0 1] /Range [0 1 0 1 0 1]"
    let encoded = expect Base64.decode(Source)
    for valid in [true, false]
    {
        var objects: Array!{u8}
        addStreamObject(ref objects, 5, ImageProperties, encoded.toSlice())
        addStreamObject(ref objects, 6, FunctionProperties, cast([..] const u8, valid ? "{ 0 }" : "{ 1 1 sub }"))
        let bytes = singlePagePdf("/XObject << /Im 5 0 R >>", cast([..] const u8, "q 8 0 0 6 0 0 cm /Im Do Q"), objects.toSlice(), "[0 0 8 6]")
        if not valid
        {
            var error: Swag.Error
            discard catch Document.decode(bytes.toSlice()) into error
            Swag.require(error.value() is Errors.UnsupportedFormatError)
            continue
        }

        let document = expect Document.decode(bytes.toSlice())
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        Swag.require(image.pixelFormat == .RGB8)
        for y in 6_s32
        {
            for x in 8_s32
            {
                let sx = Math.max(1, (x + 1) / 2) - 1
                let c  = image.pixelColor(x, y)
                Swag.require(c.r == 16 + 7 * x + 19 * y and
                             c.g == 57 + 7 * sx + 19 * y and
                             c.b == 0 and
                             c.a == 255)
            }
        }

        let exported = expect document.encode()
        let reopened = expect Document.decode(exported.toSlice())
        let readBack = unwrap onlyItem(reopened.pages[0], .Image).imageValue()
        Swag.require(Slice.equals(image.pixels.toSlice(), readBack.pixels.toSlice()))
    }
}
