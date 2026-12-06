#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    const Input: [10]u16 = [0x0001, 0x8001, 0x0000, 0x8000, 0x7BFF, 0xFBFF, 0x7C00, 0xFC00, 0x7E11, 0xFE19]
    for format in [PixelFormat.GrayF16, PixelFormat.RGBF16, PixelFormat.RGBAF16]
    {
        var image  = Image.create(17, 21, format)
        let pixels = cast([*]u16, image.pixels.storage())
        for i in image.byteCount / 2
        {
            pixels[i] = Input[(i + i / 37) % Input.count]
        }

        let encoded = expect image.encodeToBytes("half.jxr")
        let decoded = expect Image.decode("half.jxr", encoded.toSlice())
        Swag.require(decoded.width == image.width and
                     decoded.height == image.height and
                     decoded.pixelFormat == image.pixelFormat)
        let samples = cast([*] const u16, decoded.pixels.storage())
        for i in image.byteCount / 2
        {
            let expected = pixels[i] == 0x8000 ? 0_u16 : pixels[i]
            Swag.require(samples[i] == expected)
        }
    }
}
