#global #[Swag.StrictSafety]

#global private

using Swag, Core, Core.Errors, Pixel

#test
{
    Avif.registerImageEncoder()
    Avif.registerImageEncoder()
    var image = Image.create(17, 9, .Gray8)
    for index in image.pixels.count
    {
        image.pixels[index] = cast(u8, (index % 8 * 32))
    }

    let file = expect image.encodeToBytes("palette.avif")
    Swag.require(Slice.equals(file[4 until 12], "ftypavif"))
    let container = expect Heif.openContainer(file.toSlice())
    let item      = expect container.requireItem(container.primary)
    Swag.require(item.kind == Heif.boxType("av01") and item.extents.count == 1)
    let extent = item.extents[0]
    Swag.require(extent.offset + extent.size == file.count and file[extent.offset] == 0x0A)

    var configurationFound, colorFound: bool
    for property in container.properties
    {
        if property.kind == Heif.boxType("av1C")
        {
            let expected: [4] u8 = [0x81, 0, 0x1C, 0]
            Swag.require(Slice.equals(file[property.data until property.end], expected))
            configurationFound = true
        }

        if property.kind == Heif.ColorId
        {
            let expected: [11] u8 = [0x6E, 0x63, 0x6C, 0x78, 0, 1, 0, 13, 0, 1, 0x80]
            Swag.require(Slice.equals(file[property.data until property.end], expected))
            colorFound = true
        }
    }

    Swag.require(configurationFound and colorFound)
}

#test
{
    Avif.registerImageEncoder()
    let rgb16 = Image.create(8, 8, .RGB16)
    requireError(try rgb16.encodeToBytes("rgb16.avif"), UnsupportedFormatError)
    let alpha = Image.create(8, 8, .RGBA8)
    requireError(try alpha.encodeToBytes("alpha.avif"), UnsupportedFormatError)
    let oversized = Image.create(4097, 1, .Gray8)
    requireError(try oversized.encodeToBytes("oversized.avif"), UnsupportedFormatError)

    var gray = Image.create(8, 8, .Gray8)
    requireError(try gray.encodeToBytes("options.avif", 1_u8), UnsupportedFormatError)
    gray.metadata.add(ImageMetadata{signature: 1})
    requireError(try gray.encodeToBytes("metadata.avif"), UnsupportedFormatError)

    let high = Image.create(8, 8, .Gray16)
    requireError(try high.encodeToBytes("depth.avif", Avif.EncodeOptions{grayBitDepth: 11}), UnsupportedFormatError)
    requireError(try gray.encodeToBytes("depth.avif", Avif.EncodeOptions{grayBitDepth: 12}), UnsupportedFormatError)
}

#test
{
    Avif.registerImageEncoder()
    Avif.registerImageDecoder()
    var image = Image.create(23, 17, .Gray16)
    let pixels = image.pixels.toSlice()
    const Codes = [0_u32, 5, 129, 251, 513, 701, 963, 1023]
    for index in 23 * 17
    {
        Slice.storeAt(pixels, index * #sizeof(u16), cast(u16, (Codes[index % 8] * 65535 + 511) / 1023))
    }

    let file    = expect image.encodeToBytes("words.avif")
    let decoded = expect Image.decode("words.avif", file.toSlice())
    Swag.require(decoded.width == image.width and
                 decoded.height == image.height and
                 decoded.pixelFormat == .Gray16)
    Swag.require(Slice.equals(image.pixels.toSlice(), decoded.pixels.toSlice()))

    let container = expect Heif.openContainer(file.toSlice())
    for property in container.properties where property.kind == Heif.boxType("av1C")
    {
        let expected: [4] u8 = [0x81, 0, 0x5C, 0]
        Swag.require(Slice.equals(file[property.data until property.end], expected))
        return
    }

    Swag.require(false)
}

#test
{
    Avif.registerImageEncoder()
    Avif.registerImageDecoder()
    var image = Image.create(23, 17, .Gray16)
    let pixels = image.pixels.toSlice()
    const Codes = [0_u32, 5, 129, 513, 701, 963, 2047, 4095]
    for index in 23 * 17
    {
        Slice.storeAt(pixels, index * #sizeof(u16), cast(u16, (Codes[index % Codes.count] * 65535 + 2047) / 4095))
    }

    let file    = expect image.encodeToBytes("gray12.avif", Avif.EncodeOptions{grayBitDepth: 12})
    let decoded = expect Image.decode("gray12.avif", file.toSlice())
    Swag.require(decoded.width == image.width and
                 decoded.height == image.height and
                 decoded.pixelFormat == .Gray16)
    Swag.require(Slice.equals(image.pixels.toSlice(), decoded.pixels.toSlice()))

    let container = expect Heif.openContainer(file.toSlice())
    for property in container.properties where property.kind == Heif.boxType("av1C")
    {
        const Expected: [4] u8 = [0x81, 0x40, 0x7C, 0]
        Swag.require(Slice.equals(file[property.data until property.end], Expected))
        return
    }

    Swag.require(false)
}
