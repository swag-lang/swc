#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func iccImageDocument(samples: [..] const u8, iccBased: bool)->Document
{
    var objects: Array!{u8}
    if iccBased
    {
        // The decoder selects CMYK conversion from N; the profile payload is opaque here.
        addStreamObject(ref objects, 6, "/N 4 /Alternate /DeviceCMYK", cast([..] const u8, "profile payload"))
        addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /Width 3 /Height 2 /ColorSpace [/ICCBased 6 0 R] /BitsPerComponent 8", samples)
    }
    else
    {
        addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /Width 3 /Height 2 /ColorSpace /DeviceCMYK /BitsPerComponent 8", samples)
    }

    let content = cast([..] const u8, "q 3 0 0 2 0 0 cm /Im0 Do Q")
    return expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", content, objects.toSlice(), "[0 0 3 2]").toSlice())
}

// ICCBased N=4 images follow the same CMYK sample conversion and retain their raster on save.
#test
{
    const Samples: [24] u8 = [
        0, 0, 0, 0,
        32, 64, 96, 128,
        255, 0, 128, 64,
        12, 34, 56, 78,
        200, 150, 100, 50,
        255, 255, 255, 255]
    let icc     = iccImageDocument(Samples, true)
    let device  = iccImageDocument(Samples, false)
    let image   = unwrap onlyItem(icc.pages[0], .Image).imageValue()
    let control = unwrap onlyItem(device.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGB8 and image.width == 3 and image.height == 2)

    for pixel in 6
    {
        let x        = cast(s32, pixel % 3)
        let y        = cast(s32, pixel / 3)
        let c        = cast(u32, Samples[pixel * 4])
        let m        = cast(u32, Samples[pixel * 4 + 1])
        let yk       = cast(u32, Samples[pixel * 4 + 2])
        let k        = cast(u32, Samples[pixel * 4 + 3])
        let expected = Color.fromRgb(cast(u8, 255 - Math.min(255_u32, c + k)),
                                     cast(u8, 255 - Math.min(255_u32, m + k)),
                                     cast(u8, 255 - Math.min(255_u32, yk + k)))
        Swag.require(image.pixelColor(x, y) == expected)
        Swag.require(control.pixelColor(x, y) == expected)
    }

    let reopened = expect Document.decode((expect icc.encode()).toSlice())
    let saved    = unwrap onlyItem(reopened.pages[0], .Image).imageValue()
    for pixel in 6
    {
        let x = cast(s32, pixel % 3)
        let y = cast(s32, pixel / 3)
        Swag.require(saved.pixelColor(x, y) == image.pixelColor(x, y))
    }
}
