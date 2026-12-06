#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

#test
{
    Avif.registerImageEncoder()
    Avif.registerImageDecoder()
    Avif.registerImageDecoder()
    var input = Image.create(19, 9, .Gray8)
    for index in input.pixels.count
    {
        input.pixels[index] = cast(u8, (index % 8 * 32))
    }

    let bytes   = expect input.encodeToBytes("palette.avif")
    let decoded = expect Image.decode("palette.avif", bytes.toSlice())
    Swag.require(decoded.width == 19 and decoded.height == 9 and decoded.pixelFormat == .Gray8)
    Swag.require(Slice.equals(input.pixels.toSlice(), decoded.pixels.toSlice()))
    let probe = expect Image.decode("palette.avif", bytes.toSlice(), DecodeOptions{decodePixels: false})
    Swag.require(probe.width == decoded.width and probe.height == decoded.height)
    Swag.require(probe.pixelFormat == .Gray8 and not probe.pixels.count)
}

#test
{
    Avif.registerImageDecoder()

    // Independently encoded with libaom in the lossless screen content mode.
    let path  = videoFixturePath("generated-avif-libaom-monochrome-palette.avif")
    let image = expect Image.load(path)
    Swag.require(image.width == 64 and image.height == 64 and image.pixelFormat == .Gray8)
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 0x1C0BC27D)

    var rejected: Swag.Error
    discard catch Image.load(path, DecodeOptions{maxPixels: 4095}) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    var bytes = expect File.readAllBytes(path)
    var truncated: Swag.Error
    discard catch Image.decode(path, bytes[0 until bytes.count - 1]) into truncated
    Swag.require(truncated.value() is InvalidFormatError)

    let container = expect Heif.openContainer(bytes.toSlice())
    let item      = expect container.requireItem(container.primary)
    bytes[item.extents[0].offset + 2] |= 0x40     // Change the sequence header to AV1 Professional profile.
    var profile: Swag.Error
    discard catch Image.decode(path, bytes.toSlice()) into profile
    Swag.require(profile.value() is UnsupportedFormatError)
}

#test
{
    Avif.registerImageEncoder()
    Avif.registerImageDecoder()
    Swag.require(Avif.supportsPicture(4096, 2176))
    Swag.require(not Avif.supportsPicture(4096, 2177))

    var image = Image.create(4096, 5, .Gray8)
    for index in image.pixels.count
    {
        image.pixels[index] = cast(u8, (index % 8) * 32)
    }

    let file    = expect image.encodeToBytes("wide.avif")
    let decoded = expect Image.decode("wide.avif", file.toSlice())
    Swag.require(decoded.width == image.width and decoded.height == image.height)
    Swag.require(Slice.equals(image.pixels.toSlice(), decoded.pixels.toSlice()))

    let container = expect Heif.openContainer(file.toSlice())
    for property in container.properties where property.kind == Heif.boxType("av1C")
    {
        let expected: [4] u8 = [0x81, 4, 0x1C, 0]
        Swag.require(Slice.equals(file[property.data until property.end], expected))
        return
    }

    Swag.require(false)
}

#test
{
    Avif.registerImageDecoder()
    let path  = videoFixturePath("generated-avif-libaom-gray10-adaptive.avif")
    let image = expect Image.load(path)
    Swag.require(image.width == 64 and image.height == 64 and image.pixelFormat == .Gray16)
    let checksum = Core.BIG_ENDIAN ? 0x7F092B09_u32 : 0xEF878343_u32
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == checksum)

    let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
    Swag.require(probe.width == image.width and probe.height == image.height)
    Swag.require(probe.pixelFormat == .Gray16 and not probe.pixels.count)
}

#test
{
    Avif.registerImageDecoder()
    let path  = videoFixturePath("generated-avif-libaom-gray12-adaptive.avif")
    let image = expect Image.load(path)
    Swag.require(image.width == 64 and image.height == 64 and image.pixelFormat == .Gray16)
    let checksum = Core.BIG_ENDIAN ? 0x7B6C47BC_u32 : 0x7A1706F1_u32
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == checksum)
}
