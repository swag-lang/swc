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

    let planes = YuvPlanarView{luma: luma.buffer, chromaB: cb.buffer, chromaR: cr.buffer,
                               lumaStride: Width, chromaStride: ChromaWidth, width: Width, height: Height,
                               chromaShift: 1, matrix: .Bt601, studioRange: false, fullHeightChroma: true}
    var expected: Image
    planes.convertToRgb(ref expected)
    let path  = videoFixturePath("edited-unci-2vuy.heif")
    let image = expect Image.load(path)
    Swag.require(Slice.equals(image.pixels.toSlice(), expected.pixels.toSlice()))

    var bytes  = expect File.readAllBytes(path)
    let config = Slice.findSubslice(bytes.toSlice(), "uncC")
    let data   = Slice.findSubslice(bytes.toSlice(), "mdat")
    Swag.require(config != U64.Max and data != U64.Max)
    const Formats = [{name: "yuv2", order: [0_u8, 1, 3, 2]},
                     {name: "yvyu", order: [0_u8, 3, 1, 2]},
                     {name: "vyuy", order: [1_u8, 2, 0, 3]}]
    for variant in Formats
    {
        for n in 4
        {
            bytes[config + 8 + n] = cast(u8, variant.name[n])
        }

        for i in cb.count
        {
            let at = data + 4 + 4 * i
            bytes[at + variant.order[0]] = luma[2 * i]
            bytes[at + variant.order[1]] = cb[i]
            bytes[at + variant.order[2]] = cr[i]
            bytes[at + variant.order[3]] = luma[2 * i + 1]
        }

        let converted = expect Image.decode(path, bytes.toSlice())
        Swag.require(converted.width == Width and converted.height == Height and converted.pixelFormat == .RGB8)
        Swag.require(Slice.equals(converted.pixels.toSlice(), expected.pixels.toSlice()))
    }
}
