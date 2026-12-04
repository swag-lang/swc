#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    const Gray: [8]u8 = [0, 29, 86, 127, 128, 172, 245, 255]
    var image = Image.create(37, 29, .Gray8)
    for i in image.byteCount
    {
        image.pixels[i] = Gray[(i + i / 37) % Gray.count]
    }

    for overlap in [0_u8, 1_u8, 2_u8]
    {
        let encoded = expect image.encodeToBytes("bilevel.jxr", Jxr.EncodeOptions{overlap: overlap, bilevel: true})
        let decoded = expect Image.decode("bilevel.jxr", encoded.toSlice())
        Swag.require(decoded.width == image.width and
                     decoded.height == image.height and
                     decoded.pixelFormat == image.pixelFormat)
        for i in image.byteCount
        {
            Swag.require(decoded.pixels[i] == (image.pixels[i] >= 128 ? 255_u8 : 0_u8))
        }
    }
}
