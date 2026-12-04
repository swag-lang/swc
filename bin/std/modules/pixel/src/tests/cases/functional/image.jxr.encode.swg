#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    Swag.require(Image.canSave("photo.JXR") and Image.canSave("photo.wdp") and Image.canSave("photo.hdp"))
    for format in [PixelFormat.Gray8, PixelFormat.RGB8]
    {
        var image = Image.create(37, 22, format)
        for i in image.byteCount
        {
            image.pixels[i] = cast(u8, (i * 13 + (i / 9) * 31 + (i / 151) * 27) & 255)
        }

        let encoded = expect image.encodeToBytes("photo.wdp")
        let decoded = expect Image.decode("photo.wdp", encoded.toSlice())
        Swag.require(decoded.width == image.width and
                     decoded.height == image.height and
                     decoded.pixelFormat == image.pixelFormat)
        Swag.require(decoded.byteCount == image.byteCount)
        Swag.require(Memory.compare(decoded.pixels.storage(), image.pixels.storage(), image.byteCount) == 0)
    }
}

#test
{
    var image = Image.create(2, 1, .BGR8)
    const Input:  [6]u8 = [5, 95, 250, 54, 236, 191]
    const Output: [6]u8 = [250, 95, 5, 191, 236, 54]
    Memory.copy(image.pixels.storage(), Input.buffer, Input.count)
    let encoded = expect image.encodeToBytes("bgr.hdp")
    let decoded = expect Image.decode("bgr.hdp", encoded.toSlice())
    Swag.require(decoded.pixelFormat == .RGB8 and decoded.byteCount == Output.count)
    Swag.require(Memory.compare(decoded.pixels.storage(), Output.buffer, Output.count) == 0)
}
