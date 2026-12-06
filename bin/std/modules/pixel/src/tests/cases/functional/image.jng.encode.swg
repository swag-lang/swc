#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    var source = Image.create(37, 21, .BGRA8)
    for i in source.pixels.count
    {
        source.pixels[i] = cast(u8, (53 * i + i / 7) & 255)
    }

    Swag.require(Image.canSave("test.JNG"))
    let settings = Jng.EncodeOptions{jpeg: {quality: 84, chroma: .Yuv420, progressive: true}}
    let encoded  = expect source.encodeToBytes("test.JNG", settings)
    let probe    = expect Image.decode("test.jng", encoded.toSlice(), {decodePixels: false})
    Swag.require(probe.width == source.width and probe.height == source.height and probe.pixels.isEmpty())
    let actual = expect Image.decode("test.jng", encoded.toSlice())
    Swag.require(actual.pixelFormat == .RGBA8)

    let jpeg     = expect source.encodeToBytes("color.jpg", settings.jpeg)
    let color    = expect Image.decode("color.jpg", jpeg.toSlice())
    var expected = color.convertedTo(.RGBA8)
    for i in source.width * source.height
    {
        expected.pixels[4 * i + 3] = source.pixels[4 * i + 3]
    }

    Swag.require(Slice.equals(expected.pixels.toSlice(), actual.pixels.toSlice()))
}

#test
{
    for format in [PixelFormat.Gray8, PixelFormat.GrayAlpha8, PixelFormat.RGB8]
    {
        var image = Image.create(21, 17, format)
        for i in image.pixels.count
        {
            image.pixels[i] = cast(u8, (31 * i + i / 11) & 255)
        }

        let encoded = expect image.encodeToBytes("test.jng", Jng.EncodeOptions{alphaFiltering: false})
        let result  = expect Image.decode("test.jng", encoded.toSlice())
        if format == .GrayAlpha8
        {
            Swag.require(result.pixelFormat == .GrayAlpha8)
            for i in image.width * image.height
            {
                Swag.require(result.pixels[2 * i + 1] == image.pixels[2 * i + 1])
            }
        }
        else
        {
            Swag.require(result.pixelFormat == (format == .Gray8 ? .Gray8 : .BGR8))
        }
    }

    let invalid = Image.create(9, 3, .RGB16)
    var error: Swag.Error
    discard catch invalid.encode("test.jng") into error
    Swag.require(error.value() is UnsupportedFormatError)
    let valid = Image.create(9, 3, .RGB8)
    discard catch valid.encode("test.jng", Png.EncodeOptions{}) into error
    Swag.require(error.value() is BadParameterError)
}
