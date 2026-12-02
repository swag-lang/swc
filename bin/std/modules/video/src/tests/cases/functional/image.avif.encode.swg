#global if #command == Swag.CompilerCommand.Test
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
    let rgb = Image.create(8, 8, .RGB8)
    discard catch rgb.encodeToBytes("rgb.avif") as unsupportedColor
    Swag.require(unsupportedColor.value() is UnsupportedFormatError)
    let alpha = Image.create(8, 8, .RGBA8)
    discard catch alpha.encodeToBytes("alpha.avif") as unsupportedAlpha
    Swag.require(unsupportedAlpha.value() is UnsupportedFormatError)
    let oversized = Image.create(1025, 1, .Gray8)
    discard catch oversized.encodeToBytes("oversized.avif") as unsupportedSize
    Swag.require(unsupportedSize.value() is UnsupportedFormatError)

    var gray = Image.create(8, 8, .Gray8)
    discard catch gray.encodeToBytes("options.avif", 1_u8) as unsupportedOptions
    Swag.require(unsupportedOptions.value() is UnsupportedFormatError)
    gray.metadata.add(ImageMetadata{signature: 1})
    discard catch gray.encodeToBytes("metadata.avif") as unsupportedMetadata
    Swag.require(unsupportedMetadata.value() is UnsupportedFormatError)
}
