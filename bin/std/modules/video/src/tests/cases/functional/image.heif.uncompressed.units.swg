#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

#test
{
    Heif.registerImageDecoder()
    for name in ["edited-unci-deflate-tiles.heif", "edited-unci-deflate-legacy-tiles.heif", "edited-unci-zlib-rows.heif"]
    {
        let path  = videoFixturePath(name)
        let rows  = name == "edited-unci-zlib-rows.heif"
        let image = expect Image.load(path)
        Swag.require(image.width == (rows ? 9 : 34) and
                     image.height == (rows ? 7 : 10) and
                     image.pixelFormat == .RGB8)
        for y in image.height
        {
            for x in image.width
            {
                let color = image.pixelColor(x, y)
                Swag.require(color.r == ((x * 29 + y * 17) & 255))
                Swag.require(color.g == ((x * 13 + y * 39) & 255))
                Swag.require(color.b == ((x * 7 + y * 41) & 255))
            }
        }
    }

    let path  = videoFixturePath("edited-unci-deflate-legacy-tiles.heif")
    var bytes = expect File.readAllBytes(path)
    let index = Slice.findSubslice(bytes.toSlice(), "icbr")
    Swag.require(index != U64.Max)
    for position in index + 12 until index + 16
    {
        bytes[position] = 0
    }

    var error: Swag.Error
    discard catch Image.decode(path, bytes.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}
