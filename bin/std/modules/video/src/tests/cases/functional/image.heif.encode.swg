#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

func checkEncodedHeif(image: *const Image, options: Jpg.EncodeOptions)
{
    let wrapped   = expect image.encodeToBytes("image.heif", options)
    let jpeg      = expect image.encodeToBytes("image.jpg", options)
    let bytes     = wrapped.toSlice()
    let container = expect Heif.openContainer(bytes)
    let item      = expect container.requireItem(container.primary)
    var scratch: Array!{u8}
    let payload   = expect container.itemBytes(item, ref scratch)
    Swag.require(item.kind == Heif.JpegId and Slice.equals(payload, jpeg.toSlice()))

    let probe     = expect Image.decode("image.heif", bytes, DecodeOptions{decodePixels: false})
    let roundTrip = expect Image.decode("image.heif", bytes)
    var reference = expect Image.decode("image.jpg", jpeg.toSlice())
    reference.convertTo(.RGB8)
    Swag.require(probe.width == image.width and probe.height == image.height and not probe.pixels.count)
    Swag.require(roundTrip.pixelFormat == .RGB8 and Slice.equals(roundTrip.pixels.toSlice(), reference.pixels.toSlice()))
}

#test
{
    Heif.registerImageEncoder()
    Heif.registerImageEncoder()
    Heif.registerImageDecoder()
    Swag.require(Image.canSave("picture.HEIF"))

    var color = Image.create(29, 21, .RGB8)
    for y in color.height
    {
        for x in color.width
        {
            let offset = cast(u64, y * color.rowStride + 3 * x)
            color.pixels[offset]     = cast(u8, 4 * x)
            color.pixels[offset + 1] = cast(u8, 7 * y)
            color.pixels[offset + 2] = cast(u8, 3 * (x + y))
        }
    }

    checkEncodedHeif(ref color, Jpg.EncodeOptions{quality: 84, chroma: .Yuv420})
    checkEncodedHeif(ref color, Jpg.EncodeOptions{quality: 91, progressive: true})

    var gray = Image.create(15, 11, .Gray8)
    gray.fill(Color.fromRgb(91, 91, 91))
    checkEncodedHeif(ref gray, Jpg.EncodeOptions{progressive: true})
}

#test
{
    Heif.registerImageEncoder()
    Heif.registerImageDecoder()
    var image = Image.create(15, 9, .RGBA8)
    image.fill(Color.fromRgb(29, 111, 195))
    checkEncodedHeif(ref image, {})

    image.pixels[3] = 128
    var rejected: Swag.Error
    discard catch image.encodeToBytes("image.heif") into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
}
