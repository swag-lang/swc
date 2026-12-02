#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    for format in [PixelFormat.GrayAlpha8, .GrayAlpha16]
    {
        var image = Image.create(529, 509, format)
        for i in image.byteCount
        {
            image.pixels[i] = cast(u8, (i * 13 + (i % 71) * 7) & 255)
        }

        let file    = expect image.encodeToBytes("spatial-gray-alpha.jxr", Jxr.EncodeOptions{interleavedAlpha: true})
        let decoded = expect Image.decode("spatial-gray-alpha.jxr", file.toSlice())
        let size    = cast(u64, image.bytesPerPixel) / 2
        Swag.require(decoded.width == image.width and decoded.height == image.height)
        Swag.require(decoded.pixelFormat == (size == 1 ? PixelFormat.RGBA8 : PixelFormat.RGBA16))
        for pixel in image.byteCount / (size * 2)
        {
            for i in size
            {
                let gray  = image.pixels[pixel * size * 2 + i]
                let alpha = image.pixels[pixel * size * 2 + size + i]
                let at    = pixel * size * 4 + i
                Swag.require(decoded.pixels[at + 0 * size] == gray and
                             decoded.pixels[at + 1 * size] == gray and
                             decoded.pixels[at + 2 * size] == gray and
                             decoded.pixels[at + 3 * size] == alpha)
            }
        }
    }
}
