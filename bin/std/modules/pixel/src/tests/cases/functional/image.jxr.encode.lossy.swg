#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    var image = Image.create(29, 21, .RGBA8)
    for index in image.byteCount
    {
        image.pixels[index] = cast(u8, (index * 27 + (index / 9) * 51) & 255)
    }

    let lossless = expect image.encodeToBytes("color.jxr")
    let encoded  = expect image.encodeToBytes("color.jxr", Jxr.EncodeOptions{quantizer: 72})
    Swag.require(encoded.count < lossless.count)
    let container = expect Jxr.readContainer(encoded.toSlice())
    let color     = expect Jxr.readStreamHeader(container.data)
    let alpha     = expect Jxr.readStreamHeader(container.alpha)
    Swag.require(color.primary.quant[0][0] == 72 and
                 color.primary.quant[1][0] == 72 and
                 color.primary.quant[2][0] == 72)
    Swag.require(alpha.primary.quant[0][0] == 0 and
                 alpha.primary.quant[1][0] == 0 and
                 alpha.primary.quant[2][0] == 0)
    let decoded = expect Image.decode("color.jxr", encoded.toSlice())
    Swag.require(decoded.width == image.width and
                 decoded.height == image.height and
                 decoded.pixelFormat == image.pixelFormat)
    for i in image.byteCount / 4
    {
        Swag.require(decoded.pixels[i * 4 + 3] == image.pixels[i * 4 + 3])
    }
}
