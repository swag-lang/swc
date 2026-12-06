#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

#test
{
    Heif.registerImageDecoder()
    const Width  = 22
    const Height = 14
    var luma, cb, cr: [Width * Height] u8
    for y in Height
    {
        for x in Width
        {
            let at = y * Width + x
            luma[at] = cast(u8, (17 * x + 23 * y + 11) & 255)
            cb[at]   = cast(u8, 90 + (13 * x + 7 * y) % 75)
            cr[at]   = cast(u8, 85 + (7 * x + 11 * y) % 80)
        }
    }

    let planes = YuvPlanarView{luma: luma.buffer, chromaB: cb.buffer, chromaR: cr.buffer,
                               lumaStride: Width, chromaStride: Width, width: Width, height: Height,
                               chromaShift: 0, matrix: .Bt601, studioRange: false}
    var expected: Image
    planes.convertToRgb(ref expected)
    for name in ["edited-unci-yuv444-tiles.heif", "edited-unci-v308.heif"]
    {
        let image = expect Image.load(videoFixturePath(name))
        Swag.require(image.width == Width and image.height == Height and image.pixelFormat == .RGB8)
        Swag.require(Slice.equals(image.pixels.toSlice(), expected.pixels.toSlice()))
    }
}
