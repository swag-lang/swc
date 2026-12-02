#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

#test
{
    Avif.registerImageEncoder()
    Avif.registerImageDecoder()
    var input = Image.create(19, 9, .RGB8)
    for index in 19 * 9
    {
        let pair = index % 4
        input.pixels[index * 3]     = cast(u8, 23 + pair * 47)
        input.pixels[index * 3 + 1] = cast(u8, 13 + (index / 3 % 8) * 32)
        input.pixels[index * 3 + 2] = cast(u8, 95 + pair / 2 * 50)
    }

    let file    = expect input.encodeToBytes("rgb.avif")
    let decoded = expect Image.decode("rgb.avif", file.toSlice())
    Swag.require(decoded.width == 19 and decoded.height == 9 and decoded.pixelFormat == .RGB8)
    Swag.require(Slice.equals(input.pixels.toSlice(), decoded.pixels.toSlice()))
    let probe = expect Image.decode("rgb.avif", file.toSlice(), DecodeOptions{decodePixels: false})
    Swag.require(probe.width == decoded.width and probe.height == decoded.height)
    Swag.require(probe.pixelFormat == .RGB8 and not probe.pixels.count)
}

#test
{
    Avif.registerImageDecoder()
    let path = videoFixturePath("generated-avif-libaom-rgb-identity-palette.avif")
    let image = expect Image.load(path)
    Swag.require(image.width == 64 and image.height == 64 and image.pixelFormat == .RGB8)
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 0x167A8657)

    var limited: Swag.Error
    discard catch Image.load(path, DecodeOptions{maxPixels: 4095}) as limited
    Swag.require(limited.value() is UnsupportedFormatError)
}
