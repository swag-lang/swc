#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    // One picture with black and white pixels on both rows. Only the high bit of the last byte counts.
    const Data:     [8] u8  = [0, 0, 9, 2, 0x81, 0xFF, 0x42, 0x7F]
    const Expected: [18] u8 = [0, 255, 0, 0, 0, 0, 255, 0, 0,
                               255, 0, 0, 0, 0, 0, 0, 255, 255]
    Swag.require(Image.canLoad("image.WBMP"))
    let image = expect Image.decode("image.wbm", Data)
    Swag.require(image.width == 9 and image.height == 2 and image.pixelFormat == .Gray8)
    Swag.require(Slice.equals(image.pixels.toSlice(), Expected))

    let probe = expect Image.decode("image.wbmp", Data, {decodePixels: false})
    Swag.require(probe.width == 9 and probe.height == 2 and probe.pixelFormat == .Gray8 and probe.pixels.isEmpty())
}

#test
{
    // The width occupies two continuation groups, and the final packed byte has one pixel.
    var data: [22] u8
    data[2]  = 0x81
    data[3]  = 1
    data[4]  = 1
    data[21] = 0x80
    let image = expect Image.decode("wide.wbmp", data)
    Swag.require(image.width == 129 and image.height == 1 and image.pixels[128] == 255)

    var rejected: Swag.Error
    discard catch Image.decode("wide.wbmp", data, {maxPixels: 128}) as rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    discard catch Image.decode("truncated.wbmp", data[0 until 21]) as rejected
    Swag.require(rejected.value() is InvalidFormatError)
    const TooLarge: [8] u8 = [0, 0, 0x90, 0x80, 0x80, 0x80, 0, 1]
    discard catch Image.decode("overflow.wbmp", TooLarge) as rejected
    Swag.require(rejected.value() is InvalidFormatError)
}
