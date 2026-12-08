#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

#test
{
    Heif.registerImageEncoder()
    Heif.registerImageDecoder()
    for format in [PixelFormat.RGB8, .RGBA8]
    {
        var image = Image.create(9, 7, format)
        for index in image.byteCount
        {
            image.pixels[index] = cast(u8, (index * 37 + 25) & 255)
        }

        let bytes   = expect image.encodeToBytes("picture.heif", Heif.UncompressedEncodeOptions{})
        let decoded = expect Image.decode("picture.heif", bytes.toSlice())
        Swag.require(decoded.width == image.width and
                     decoded.height == image.height and
                     decoded.pixelFormat == format)
        Swag.require(Slice.equals(image.pixels.toSlice(), decoded.pixels.toSlice()))

        let container = expect Heif.openContainer(bytes.toSlice())
        let item      = expect container.requireItem(container.primary)
        var storage: Array!{u8}
        let payload   = expect container.itemBytes(item, ref storage)
        Swag.require(item.kind == Heif.UncompressedId and payload.count == image.byteCount)
        let stride = cast(u64, image.rowStride)
        for y in cast(u64, image.height)
        {
            let fromRow = (cast(u64, image.height - 1) - y) * stride
            let toRow   = y * stride
            Swag.require(Slice.equals(payload[toRow until toRow + stride], image.pixels.toSlice()[fromRow until fromRow + stride]))
        }
    }

    let gray = Image.create(9, 7, .GrayAlpha8)
    var error: Swag.Error
    discard catch gray.encodeToBytes("picture.heif", Heif.UncompressedEncodeOptions{}) into error
    Swag.require(error.value() is UnsupportedFormatError)
}

#test
{
    Heif.registerImageEncoder()
    Heif.registerImageDecoder()
    for format in [PixelFormat.RGB16, .RGBA16]
    {
        var image = Image.create(9, 7, format)
        let words = cast([*] u16, image.pixels.storage())
        for index in image.byteCount / 2
        {
            words[index] = cast(u16, (index * 19013 + 351) & 65535)
        }

        let bytes   = expect image.encodeToBytes("picture.heif", Heif.UncompressedEncodeOptions{})
        let decoded = expect Image.decode("picture.heif", bytes.toSlice())
        Swag.require(decoded.width == image.width and
                     decoded.height == image.height and
                     decoded.pixelFormat == format)
        Swag.require(Slice.equals(image.pixels.toSlice(), decoded.pixels.toSlice()))

        let container = expect Heif.openContainer(bytes.toSlice())
        let item      = expect container.requireItem(container.primary)
        var storage: Array!{u8}
        let payload   = expect container.itemBytes(item, ref storage)
        Swag.require(payload.count == image.byteCount)
        let lastRow = cast(u64, image.height - 1) * cast(u64, image.rowStride) / 2
        Swag.require(payload[0] == cast(u8, words[lastRow] >> 8))
        Swag.require(payload[1] == cast(u8, words[lastRow] & 255))
    }
}

#test
{
    Heif.registerImageEncoder()
    Heif.registerImageDecoder()
    for format in [PixelFormat.RGB8, .RGBA16]
    {
        var image = Image.create(128, 64, format)
        for index in image.byteCount
        {
            image.pixels[index] = cast(u8, (index % 29) * 7)
        }

        for method in [Heif.UncompressedCompressionMode.Deflate, .Zlib]
        {
            let bytes = expect image.encodeToBytes("picture.heif", Heif.UncompressedEncodeOptions{compression: method})
            Swag.require(bytes.count < image.byteCount / 3)
            let decoded = expect Image.decode("picture.heif", bytes.toSlice())
            Swag.require(decoded.width == image.width and
                         decoded.height == image.height and
                         decoded.pixelFormat == image.pixelFormat)
            Swag.require(Slice.equals(image.pixels.toSlice(), decoded.pixels.toSlice()))
        }
    }
}

#test
{
    Heif.registerImageEncoder()
    Heif.registerImageDecoder()
    for format in [PixelFormat.Gray8, .Gray16]
    {
        var image = Image.create(43, 21, format)
        for index in image.byteCount
        {
            image.pixels[index] = cast #wrap(u8, (index % 87) * 3)
        }

        for method in [Heif.UncompressedCompressionMode.None, .Deflate, .Zlib]
        {
            let bytes   = expect image.encodeToBytes("picture.heif", Heif.UncompressedEncodeOptions{compression: method})
            let decoded = expect Image.decode("picture.heif", bytes.toSlice())
            Swag.require(decoded.width == image.width and
                         decoded.height == image.height and
                         decoded.pixelFormat == format)
            Swag.require(Slice.equals(image.pixels.toSlice(), decoded.pixels.toSlice()))
        }
    }
}
