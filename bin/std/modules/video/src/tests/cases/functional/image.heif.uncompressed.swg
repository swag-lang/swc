#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

#test
{
    Heif.registerImageDecoder()
    for name in ["edited-unci-rgb3.heif", "edited-unci-rgba.heif", "edited-unci-abgr.heif", "edited-unci-aligned.heif"]
    {
        let path   = videoFixturePath(name)
        let alpha  = name == "edited-unci-rgba.heif" or name == "edited-unci-abgr.heif"
        let format = alpha ? PixelFormat.RGBA8 : PixelFormat.RGB8
        let image  = expect Image.load(path)
        let probe  = expect Image.load(path, DecodeOptions{decodePixels: false})
        Swag.require(image.width == 9 and image.height == 7 and image.pixelFormat == format)
        Swag.require(probe.width == 9 and
                     probe.height == 7 and
                     probe.pixelFormat == format and
                     not probe.pixels.count)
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
}

#test
{
    Heif.registerImageDecoder()
    let path          = videoFixturePath("edited-unci-abgr.heif")
    var bytes         = expect File.readAllBytes(path)
    let configuration = Slice.findSubslice(bytes.toSlice(), "uncC")
    Swag.require(configuration != U64.Max and bytes[configuration + 4] == 1)
    bytes[configuration + 4] = 3
    var error: Swag.Error
    discard catch Image.decode(path, bytes.toSlice()) into error
    Swag.require(error.value() is UnsupportedFormatError)

    bytes[configuration + 4] = 1
    let extent = Slice.findSubslice(bytes.toSlice(), "ispe")
    Swag.require(extent != U64.Max and bytes[extent + 11] == 9)
    bytes[extent + 11] = 10
    discard catch Image.decode(path, bytes.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}
