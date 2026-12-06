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
    for fixture in ["generated-avif-libaom-rgb-identity-palette.avif",
                    "generated-avif-libaom-rgb-adaptive-palette.avif"]
    {
        let path  = videoFixturePath(fixture)
        let image = expect Image.load(path)
        Swag.require(image.width == 64 and image.height == 64 and image.pixelFormat == .RGB8)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 0x167A8657)

        var limited: Swag.Error
        discard catch Image.load(path, DecodeOptions{maxPixels: 4095}) into limited
        Swag.require(limited.value() is UnsupportedFormatError)
    }
}

#test
{
    Avif.registerImageEncoder()
    Avif.registerImageDecoder()
    var input = Image.create(48, 24, .RGB8)
    for y in 24
    {
        for x in 48
        {
            let offset = (y * 48 + x) * 3
            if x < 24
            {
                input.pixels[offset]     = cast(u8, 29 + x % 8 + y % 4)
                input.pixels[offset + 1] = cast(u8, 32 + x % 8 + 2 * (y % 8))
                input.pixels[offset + 2] = cast(u8, 99 + y % 8)
            }
            else
            {
                input.pixels[offset]     = cast(u8, ((7 * x + 13 * y) & 255))
                input.pixels[offset + 1] = cast(u8, ((3 * x + 11 * y) & 255))
                input.pixels[offset + 2] = cast(u8, ((23 * x + 17 * y) & 255))
            }
        }
    }

    let regular = expect input.encodeToBytes("photo.avif")
    let compact = expect input.encodeToBytes("photo.avif", Avif.EncodeOptions{compact: true})
    Swag.require(compact.count < regular.count)
    let first  = expect Image.decode("photo.avif", regular.toSlice())
    let second = expect Image.decode("photo.avif", compact.toSlice())
    var originalError, compactError: u64
    for index in input.pixels.count
    {
        let source = cast(s32, input.pixels[index])
        let a      = source - first.pixels[index]
        let b      = source - second.pixels[index]
        originalError += cast(u64, a * a)
        compactError  += cast(u64, b * b)
    }

    Swag.require(compactError <= originalError)
}
