#global #[Swag.StrictSafety]
using Swag, Core

#test
{
    var image  = Image.create(17, 21, .GrayAlpha16)
    let source = pixelValues!{u16}(image.pixels.toSlice())
    for i in image.byteCount / 2
    {
        source[i] = cast(u16, (i * 17021 + i * (i % 41) * 13) & 65535)
    }

    for interleaved in [false, true]
    {
        let file      = expect image.encodeToBytes("luminance-alpha.jxr", Jxr.EncodeOptions{overlap: 2, frequency: true, interleavedAlpha: interleaved})
        let container = expect Jxr.readContainer(file.toSlice())
        let stream    = expect Jxr.readStreamHeader(container.data)
        Swag.require(stream.primary.model == .Gray and stream.outputModel == 7)
        let decoded = expect Image.decode("luminance-alpha.jxr", file.toSlice())
        Swag.require(decoded.width == image.width and
                     decoded.height == image.height and
                     decoded.pixelFormat == .RGBA16)
        let result = pixelValues!{u16}(decoded.pixels.toSlice())
        for pixel in image.byteCount / 4
        {
            for component in 3_u32
            {
                Swag.require(result[pixel * 4 + component] == source[pixel * 2])
            }

            Swag.require(result[pixel * 4 + 3] == source[pixel * 2 + 1])
        }
    }
}
