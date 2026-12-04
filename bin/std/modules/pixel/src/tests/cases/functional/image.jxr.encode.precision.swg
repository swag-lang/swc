#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    for format in [PixelFormat.Gray16, PixelFormat.RGB16, PixelFormat.RGBA16, PixelFormat.RGBA8]
    {
        var image = Image.create(17, 19, format)
        if format.bitDepth() == 16
        {
            let words = cast([*]u16, image.pixels.storage())
            for index in image.byteCount / 2
            {
                words[index] = cast(u16, (index * 5329 + (index / 9) * 2953) & 65535)
            }
        }
        else
        {
            for index in image.byteCount
            {
                image.pixels[index] = cast(u8, (index * 17 + (index / 7) * 31) & 255)
            }
        }

        let encoded   = expect image.encodeToBytes("precision.jxr")
        let container = expect Jxr.readContainer(encoded.toSlice())
        Swag.require((container.alpha.count != 0) == format.hasAlpha())
        let decoded = expect Image.decode("precision.jxr", encoded.toSlice())
        Swag.require(decoded.width == image.width and
                     decoded.height == image.height and
                     decoded.pixelFormat == image.pixelFormat)
        Swag.require(Memory.compare(decoded.pixels.storage(), image.pixels.storage(), image.byteCount) == 0)
    }
}
