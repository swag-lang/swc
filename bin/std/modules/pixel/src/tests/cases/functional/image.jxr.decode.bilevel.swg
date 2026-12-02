#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    var image = Image.create(641, 419, .Gray8)
    for i in image.byteCount
    {
        image.pixels[i] = ((i / 641 + i / 39) & 1) != 0 ? 255 : 0
    }

    let file    = expect image.encodeToBytes("large-bilevel.jxr", Jxr.EncodeOptions{bilevel: true})
    let decoded = expect Image.decode("large-bilevel.jxr", file.toSlice())
    Swag.require(decoded.width == image.width and
                 decoded.height == image.height and
                 decoded.pixelFormat == image.pixelFormat)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), image.pixels.toSlice()))
}
