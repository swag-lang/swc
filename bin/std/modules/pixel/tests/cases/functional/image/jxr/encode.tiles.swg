using Swag, Core, Core.Errors

#test
{
    var image = Image.create(1035, 1000, .Gray8)
    for y in cast(u64, image.height)
    {
        let row = image.pixels.storage() + y * cast(u64, image.rowStride)
        for x in cast(u64, image.width)
        {
            row[x] = cast(u8, (x * 7 + y * 11 + (x / 13) * 5) & 255)
        }
    }

    let encoded   = expect image.encodeToBytes("tiles.jxr")
    let container = expect Jxr.readContainer(encoded.toSlice())
    let stream    = expect Jxr.readStreamHeader(container.data)
    Swag.require(stream.tileWidths.count == 2 and stream.tileHeights.count == 1 and stream.offsets.count == 2)
    let decoded = expect Image.decode("tiles.jxr", encoded.toSlice())
    Swag.require(decoded.width == image.width and
                 decoded.height == image.height and
                 decoded.pixelFormat == image.pixelFormat)
    Swag.require(Memory.compare(decoded.pixels.storage(), image.pixels.storage(), image.byteCount) == 0)

    // The second tile is decoded by a worker, and its missing end must refuse the picture.
    var error: Swag.Error
    discard catch Image.decode("tiles.jxr", encoded.toSlice()[until encoded.count - 500]) into error
    Swag.require(error.value() is InvalidFormatError)
}
