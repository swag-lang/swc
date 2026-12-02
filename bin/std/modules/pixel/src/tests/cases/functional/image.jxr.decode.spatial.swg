#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    var image = Image.create(531, 499, .RGB16)
    let words = cast([*]u16, image.pixels.storage())
    for index in image.byteCount / 2
    {
        words[index] = cast(u16, (index * 1013 + (index / 1081) * 2953) & 65535)
    }

    let encoded = expect image.encodeToBytes("projection.jxr")
    let decoded = expect Image.decode("projection.jxr", encoded.toSlice())
    Swag.require(decoded.width == image.width and
                 decoded.height == image.height and
                 decoded.pixelFormat == image.pixelFormat)
    Swag.require(Memory.compare(decoded.pixels.storage(), image.pixels.storage(), image.byteCount) == 0)
}
