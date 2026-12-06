#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    var image  = Image.create(67, 49, .RGBA16)
    let source = cast([*]u16, image.pixels.storage())
    for i in image.byteCount / 2
    {
        source[i] = cast(u16, (i * 17021 + i * (i % 41) * 13) & 65535)
    }

    let lossless = expect image.encodeToBytes("lossless.jxr")
    let trimmed  = expect image.encodeToBytes("trim-spatial.jxr", Jxr.EncodeOptions{trimFlexbits: 4})
    let ordered  = expect image.encodeToBytes("trim-frequency.jxr", Jxr.EncodeOptions{trimFlexbits: 4, frequency: true})
    Swag.require(trimmed.count < lossless.count)
    let spatial   = expect Image.decode("trim-spatial.jxr", trimmed.toSlice())
    let frequency = expect Image.decode("trim-frequency.jxr", ordered.toSlice())
    Swag.require(spatial.pixelFormat == image.pixelFormat and
                 spatial.width == image.width and
                 spatial.height == image.height)
    Swag.require(Slice.equals(spatial.pixels.toSlice(), frequency.pixels.toSlice()))
    Swag.require(not Slice.equals(spatial.pixels.toSlice(), image.pixels.toSlice()))

    let output = cast([*] const u16, spatial.pixels.storage())
    for pixel in image.byteCount / 8
    {
        Swag.require(output[pixel * 4 + 3] == source[pixel * 4 + 3])
    }
}
