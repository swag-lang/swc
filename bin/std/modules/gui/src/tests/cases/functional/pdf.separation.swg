#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// The tint function clamps its input and output while the image key uses stored samples.
#test
{
    const Samples: [6] u8 = [0x07, 0xF0, 0xFC, 0xF0, 0x07, 0xF9]
    const Function = "<< /FunctionType 2 /Domain [0.2 0.8] /Range [0 0.8 0 1 0 1] /C0 [1 0.93 0.87] /C1 [0.04 0.49 0.25] /N 1.5 >>"
    const Dictionary = "/Type /XObject /Subtype /Image /ColorSpace /Spot /Width 5 /Height 2 /BitsPerComponent 4 /Decode [0.9 0.1] /Mask [3 7]"
    const Content = "q 5 0 0 2 0 0 cm /Im Do Q"
    var objects: Array!{u8}
    addStreamObject(&objects, 5, Dictionary, Samples)
    let resources = Format.toString("/XObject << /Im 5 0 R >> /ColorSpace << /Spot [/Separation /SpotGreen /DeviceRGB %] >>", Function)
    let bytes     = singlePagePdf(resources.toString(), cast(const [..] u8, Content), objects.toSlice(), "[0 0 5 2]")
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
