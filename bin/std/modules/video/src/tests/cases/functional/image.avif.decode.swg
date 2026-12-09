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
    Avif.registerImageEncoder()
    Avif.registerImageDecoder()
    var source = Image.create(19, 9, .Gray8)
    for index in source.pixels.count
    {
        source.pixels[index] = cast(u8, (index % 8) * 32)
    }

    let bytes = expect source.encodeToBytes("renamed.avif")
    let image = expect Image.decode("picture.png", bytes.toSlice())
    Swag.require(image.width == 19 and image.height == 9 and image.pixelFormat == .Gray8)
    Swag.require(Slice.equals(image.pixels.toSlice(), source.pixels.toSlice()))
}

#test
{
    Avif.registerImageDecoder()
    let path      = videoFixturePath("generated-avif-libaom-monochrome-palette.avif")
    var bytes     = expect File.readAllBytes(path)
    let container = expect Heif.openContainer(bytes.toSlice())
    let item      = expect container.requireItem(container.primary)
    var found     = false
    for association in item.associations
    {
        let index = association & 0x7FFF
        if index and container.properties[index - 1].kind == Heif.PixelInfoId
        {
            let property = container.properties[index - 1]
            bytes[property.data - 4] = 'i'
            bytes[property.data - 3] = 'r'
            bytes[property.data - 2] = 'o'
            bytes[property.data - 1] = 't'
            found = true
            break
        }
    }

    Swag.require(found)
    var rejected: Swag.Error
    discard catch Image.decode("malformed-rotation.avif", bytes.toSlice()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

#test
{
    Avif.registerImageEncoder()
    Avif.registerImageDecoder()
    var source = Image.create(19, 9, .Gray8)
    for index in source.pixels.count
    {
        source.pixels[index] = cast(u8, (index % 8) * 32)
    }

    var encoded   = expect source.encodeToBytes("unrotated.avif")
    var original  = expect Image.decode("unrotated.avif", encoded.toSlice())
    let container = expect Heif.openContainer(encoded.toSlice())
    let item      = expect container.requireItem(container.primary)
    var propertyStart, propertyEnd: u64
    var found     = false
    for association in item.associations
    {
        let index = association & 0x7FFF
        if index and container.properties[index - 1].kind == Heif.PixelInfoId
        {
            let property = container.properties[index - 1]
            propertyStart = property.data - 8
            propertyEnd   = property.end
            found         = true
            break
        }
    }

    Swag.require(found)

    func readBigEndianU16(bytes: [..] const u8, offset: u64)->u16 =>
        (cast(u16, bytes[offset]) << 8) | cast(u16, bytes[offset + 1])

    func readBigEndianU32(bytes: [..] const u8, offset: u64)->u32 =>
        (cast(u32, bytes[offset]) << 24) |
        (cast(u32, bytes[offset + 1]) << 16) |
        (cast(u32, bytes[offset + 2]) << 8) |
        cast(u32, bytes[offset + 3])

    func bigEndianBytes(value: u32)->[4] u8
    {
        return [cast(u8, value >> 24), cast(u8, (value >> 16) & 0xFF),
                cast(u8, (value >> 8) & 0xFF), cast(u8, value & 0xFF)]
    }

    func addBigEndianU32(target: *Array!{u8}, value: u32)
    {
        target.add(bigEndianBytes(value))
    }

    func writeBigEndianU32(target: *Array!{u8}, offset: u64, value: u32)
    {
        let bytes = bigEndianBytes(value)
        for index in bytes.count
        {
            (deref target)[offset + index] = bytes[index]
        }
    }

    const QuarterTurnClockwise = 3_u8
    let replacementSize = 9_u64
    let removed         = propertyEnd - propertyStart - replacementSize
    var transformed: Array!{u8}
    transformed.add(encoded.toSlice()[until propertyStart])
    addBigEndianU32(ref transformed, cast(u32, replacementSize))
    transformed.add("irot")
    transformed.add(QuarterTurnClockwise)
    transformed.add(encoded.toSlice()[propertyEnd to])

    // This writer emits one v0 iloc entry with a four-byte absolute media extent.
    let iloc = Slice.findSubslice(encoded.toSlice(), "iloc")
    let ipco = Slice.findSubslice(encoded.toSlice(), "ipco")
    let iprp = Slice.findSubslice(encoded.toSlice(), "iprp")
    let meta = Slice.findSubslice(encoded.toSlice(), "meta")
    Swag.require(iloc != Swag.U64.Max and
                 ipco != Swag.U64.Max and
                 iprp != Swag.U64.Max and
                 meta != Swag.U64.Max)
    Swag.require(encoded[iloc + 4] == 0 and
                 readBigEndianU16(encoded.toSlice(), iloc + 8) == 0x4400 and
                 readBigEndianU16(encoded.toSlice(), iloc + 10) == 1 and
                 readBigEndianU16(encoded.toSlice(), iloc + 16) == 1)

    let extentOffset = iloc + 18
    let oldOffset    = readBigEndianU32(encoded.toSlice(), extentOffset)
    Swag.require(oldOffset >= removed)
    writeBigEndianU32(ref transformed, ipco - 4, readBigEndianU32(encoded.toSlice(), ipco - 4) - cast(u32, removed))
    writeBigEndianU32(ref transformed, iprp - 4, readBigEndianU32(encoded.toSlice(), iprp - 4) - cast(u32, removed))
    writeBigEndianU32(ref transformed, meta - 4, readBigEndianU32(encoded.toSlice(), meta - 4) - cast(u32, removed))

    // iloc follows iprp in this writer, so its field moved with the shortened property.
    writeBigEndianU32(ref transformed, extentOffset - removed, oldOffset - cast(u32, removed))

    var expected = Image.create(original.width, original.height, original.pixelFormat)
    Memory.copy(expected.pixels.storage(), original.pixels.storage(), original.byteCount)
    expected.orient(6)
    let oriented = expect Image.decode("rotated.avif", transformed.toSlice())
    Swag.require(oriented.width == 9 and oriented.height == 19)
    Swag.require(oriented.width == expected.width and oriented.height == expected.height)
    Swag.require(Slice.equals(oriented.pixels.toSlice(), expected.pixels.toSlice()))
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
