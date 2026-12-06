#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    var image  = Image.create(33, 19, .RGBA16)
    let source = cast([*]u16, image.pixels.storage())
    for i in image.byteCount / 2
    {
        source[i] = cast(u16, (i * 17021 + i * (i % 41) * 13) & 65535)
    }

    for frequency in [false, true]
    {
        let settings  = Jxr.EncodeOptions{quantizer: 44, overlap: 2, frequency: frequency, interleavedAlpha: true}
        let joined    = expect image.encodeToBytes("interleaved.jxr", settings)
        let separate  = expect image.encodeToBytes("separate.jxr", Jxr.EncodeOptions{quantizer: 44, overlap: 2, frequency: frequency})
        let container = expect Jxr.readContainer(joined.toSlice())
        let stream    = expect Jxr.readStreamHeader(container.data)
        Swag.require(container.hasAlpha and container.alpha.count == 0 and stream.alphaPlane)

        let actual   = expect Image.decode("interleaved.jxr", joined.toSlice())
        let expected = expect Image.decode("separate.jxr", separate.toSlice())
        Swag.require(actual.width == image.width and
                     actual.height == image.height and
                     actual.pixelFormat == image.pixelFormat)
        Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
        let output = cast([*] const u16, actual.pixels.storage())
        for pixel in image.byteCount / 8
        {
            Swag.require(output[pixel * 4 + 3] == source[pixel * 4 + 3])
        }
    }
}
