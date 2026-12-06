#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

#test
{
    Heif.registerImageDecoder()
    const Width       = 34
    const Height      = 22
    const ChromaWidth = Width / 2
    var luma: [Width * Height] u8
    for y in Height
    {
        for x in Width
        {
            luma[y * Width + x] = cast(u8, (17 * x + 23 * y + 11) & 255)
        }
    }

    var cb, cr: [ChromaWidth * Height] u8
    for y in Height
    {
        for x in ChromaWidth
        {
            let at = y * ChromaWidth + x
            cb[at] = cast(u8, 90 + (13 * x + 7 * y) % 75)
            cr[at] = cast(u8, 85 + (7 * x + 11 * y) % 80)
        }
    }

    var planes = YuvPlanarView{luma: luma.buffer, chromaB: cb.buffer, chromaR: cr.buffer,
                               lumaStride: Width, chromaStride: ChromaWidth, width: Width, height: Height,
                               chromaShift: 1, matrix: .Bt601, studioRange: false}
    for name in ["edited-unci-nv21.heif", "edited-unci-yuv422-aligned.heif"]
    {
        planes.fullHeightChroma = name == "edited-unci-yuv422-aligned.heif"
        var expected: Image
        planes.convertToRgb(ref expected)
        let image = expect Image.load(videoFixturePath(name))
        Swag.require(image.width == Width and image.height == Height and image.pixelFormat == .RGB8)
        Swag.require(Slice.equals(image.pixels.toSlice(), expected.pixels.toSlice()))
    }
}
