#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    var image = Image.create(37, 29, .RGBA8)
    for i in image.byteCount
    {
        image.pixels[i] = cast(u8, (i * 13 + i * (i % 37)) & 255)
    }

    for subset, index in [Jxr.Subbands.All, .WithoutFlexbits, .WithoutHighpass, .DcOnly]
    {
        let spatial   = expect image.encodeToBytes("spatial.jxr", Jxr.EncodeOptions{subbands: subset, overlap: 2})
        let ordered   = expect image.encodeToBytes("ordered.jxr", Jxr.EncodeOptions{subbands: subset, overlap: 2, frequency: true})
        let container = expect Jxr.readContainer(ordered.toSlice())
        let stream    = expect Jxr.readStreamHeader(container.data)
        let alpha     = expect Jxr.readStreamHeader(container.alpha)
        Swag.require(stream.primary.bands == 4 - index and stream.offsets.count == 4 - index)
        Swag.require(alpha.primary.bands == 4 and alpha.offsets.count == 4)

        let unpacked = expect Image.decode("spatial.jxr", spatial.toSlice())
        let other    = expect Image.decode("ordered.jxr", ordered.toSlice())
        Swag.require(Slice.equals(unpacked.pixels.toSlice(), other.pixels.toSlice()))
        Swag.require(unpacked.width == image.width and
                     unpacked.height == image.height and
                     unpacked.pixelFormat == image.pixelFormat)
        for pixel in image.byteCount / 4
        {
            Swag.require(unpacked.pixels[pixel * 4 + 3] == image.pixels[pixel * 4 + 3])
        }
    }
}
