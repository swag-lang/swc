using Core, Pixel, Pdf

// CPU magnification replicates the pixels of an image grown fourfold, as a reference rasterizer does
// when the image does not ask for smooth sampling, and keeps declared and smaller enlargements bilinear.
#test
{
    const Image   = "/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width 4 /Height 4 /BitsPerComponent 8"
    const Pattern = [0_u8, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255]
    const Marks   = """

        q 16 0 0 16 0 0 cm /A Do Q
        q 16 0 0 16 16 0 cm /B Do Q
        q 16 0 0 16 32 0 cm /C Do Q
        q 8 0 0 8 48 0 cm /A Do Q
        q 8 0 0 8 56 0 cm /C Do Q
        q 12 0 0 12 64 0 cm /A Do Q

        """
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Image, Pattern)
    addStreamObject(ref objects, 6, Format.toString("% /Interpolate false", Image).toString(), Pattern)
    addStreamObject(ref objects, 7, Format.toString("% /Interpolate true", Image).toString(), Pattern)
    let bytes  = singlePagePdf("/XObject << /A 5 0 R /B 6 0 R /C 7 0 R >>", cast([..] const u8, Marks), objects.toSlice(), "[0 0 80 16]")
    let source = expect Document.decode(bytes.toSlice())
    var page   = source.pages[0]
    let pixels = expect page.render({scale: 1})

    // Replicated: each source column is a block of equal pixels with a hard edge.
    Swag.require(pixels.pixelColor(2, 6).r == 0 and pixels.pixelColor(5, 6).r == 255)
    Swag.require(pixels.pixelColor(18, 6).r == 0 and pixels.pixelColor(21, 6).r == 255)

    // Smooth: the same pixels blend, whether declared or only a smaller enlargement.
    for first in [32_s32, 48, 56, 64]
    {
        var blended = 0
        for x in first until first + 16
        {
            let value = pixels.pixelColor(x, 12).r
            blended += value > 0 and value < 255 ? 1 : 0
        }

        Swag.require(blended >= 2, Format.toString("blended % at %", blended, first).toString())
    }
}
