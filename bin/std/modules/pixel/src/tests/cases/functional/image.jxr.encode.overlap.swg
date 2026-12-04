#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    var image = Image.create(33, 21, .RGBA16)
    let words = cast([*]u16, image.pixels.storage())
    for index in image.byteCount / 2
    {
        words[index] = cast(u16, (index * 8317 + (index / 5) * 317 + (index / 221) * 29) & 65535)
    }

    for overlap in [1_u8, 2]
    {
        let encoded   = expect image.encodeToBytes("overlap.jxr", Jxr.EncodeOptions{overlap: overlap})
        let container = expect Jxr.readContainer(encoded.toSlice())
        let color     = expect Jxr.readStreamHeader(container.data)
        let alpha     = expect Jxr.readStreamHeader(container.alpha)
        Swag.require(color.hardTiles and
                     color.overlap == overlap and
                     alpha.hardTiles and
                     alpha.overlap == overlap)
        let decoded = expect Image.decode("overlap.jxr", encoded.toSlice())
        Swag.require(decoded.width == image.width and
                     decoded.height == image.height and
                     decoded.pixelFormat == image.pixelFormat)
        Swag.require(Memory.compare(decoded.pixels.storage(), image.pixels.storage(), image.byteCount) == 0)
    }
}
