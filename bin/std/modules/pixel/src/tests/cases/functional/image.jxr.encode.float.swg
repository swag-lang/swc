#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    const Input: [12]u32 = [0x80000000, 0x3F7FFFFF, 0x3F8017FF, 0xC3800100, 0x00800000, 0x00000001,
                            0x19000000, 0x19800000, 0x7F800000, 0xFF800000, 0x7FC12345, 0xBF800000]
    const Expected: [12]u32 = [0, 0x3F800000, 0x3F801800, 0xC3800000, 0, 0,
                               0x19800000, 0x19800000, 0x7F800000, 0xFF800000, 0x7FC12400, 0xBF800000]
    for format in [PixelFormat.GrayF32, PixelFormat.RGBF32, PixelFormat.RGBAF32]
    {
        var image  = Image.create(29, 19, format)
        let pixels = cast([*]u32, image.pixels.storage())
        for i in image.byteCount / 4
        {
            pixels[i] = Input[(i + i / 37) % Input.count]
        }

        let encoded = expect image.encodeToBytes("float.jxr")
        let decoded = expect Image.decode("float.jxr", encoded.toSlice())
        Swag.require(decoded.width == image.width and
                     decoded.height == image.height and
                     decoded.pixelFormat == image.pixelFormat)
        let samples = cast([*] const u32, decoded.pixels.storage())
        for i in image.byteCount / 4
        {
            Swag.require(samples[i] == Expected[(i + i / 37) % Expected.count])
        }
    }
}
