#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

#test
{
    Heif.registerImageDecoder()
    for name in ["edited-unci-deflate.heif", "edited-unci-zlib.heif"]
    {
        let path   = videoFixturePath(name)
        let alpha  = name == "edited-unci-zlib.heif"
        let format = alpha ? PixelFormat.RGBA8 : PixelFormat.RGB8
        let image  = expect Image.load(path)
        Swag.require(image.width == 9 and image.height == 7 and image.pixelFormat == format)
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

    let path  = videoFixturePath("edited-unci-zlib.heif")
    var bytes = expect File.readAllBytes(path)
    bytes[bytes.count - 1] ^= 1     // Last byte of the Adler-32 checksum.
    var error: Swag.Error
    discard catch Image.decode(path, bytes.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)

    let indexed = Slice.findSubslice(bytes.toSlice(), "icef")
    Swag.require(indexed != U64.Max and bytes[indexed + 13] == 0)
    bytes[indexed + 13] = 0x7F
    discard catch Image.decode(path, bytes.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}
