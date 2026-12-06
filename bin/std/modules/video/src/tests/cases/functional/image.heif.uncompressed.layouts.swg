#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

#test
{
    Heif.registerImageDecoder()
    for name in ["edited-unci-packed-tiles.heif", "edited-unci-planar-tiles.heif",
                 "edited-unci-row-tiles.heif", "edited-unci-component-tiles.heif"]
    {
        let path   = videoFixturePath(name)
        let alpha  = name == "edited-unci-planar-tiles.heif" or name == "edited-unci-component-tiles.heif"
        let format = alpha ? PixelFormat.RGBA8 : PixelFormat.RGB8
        let image  = expect Image.load(path)
        Swag.require(image.width == 34 and image.height == 10 and image.pixelFormat == format)
        for y in image.height
        {
            for x in image.width
            {
                let color = image.pixelColor(x, y)
                Swag.require(color.r == ((x * 29 + y * 17) & 255))
                Swag.require(color.g == ((x * 13 + y * 39) & 255))
                Swag.require(color.b == ((x * 7 + y * 41) & 255))
                Swag.require(color.a == (alpha ? (91 + x * 19 + y * 23) & 255 : 255))
            }
        }
    }

    let path   = videoFixturePath("edited-unci-packed-tiles.heif")
    var bytes  = expect File.readAllBytes(path)
    let extent = Slice.findSubslice(bytes.toSlice(), "ispe")
    Swag.require(extent != U64.Max and bytes[extent + 11] == 34)
    bytes[extent + 11] = 35
    var error: Swag.Error
    discard catch Image.decode(path, bytes.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}
