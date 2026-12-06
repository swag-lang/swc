#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    // One picture with black and white pixels on both rows. Only the high bit of the last byte counts.
    const Data:     [8] u8  = [0, 0, 9, 2, 0x81, 0xFF, 0x42, 0x7F]
    const Expected: [18] u8 = [0, 255, 0, 0, 0, 0, 255, 0, 0,
                               255, 0, 0, 0, 0, 0, 0, 255, 255]
    Swag.require(Image.canLoad("image.WBMP"))
    let image = expect Image.decode("image.wbm", Data)
    Swag.require(image.width == 9 and image.height == 2 and image.pixelFormat == .Gray8)
    Swag.require(Slice.equals(image.pixels.toSlice(), Expected))

    let probe = expect Image.decode("image.wbmp", Data, {decodePixels: false})
    Swag.require(probe.width == 9 and probe.height == 2 and probe.pixelFormat == .Gray8 and probe.pixels.isEmpty())
}

#test
{
    // The width occupies two continuation groups, and the final packed byte has one pixel.
    var data: [22] u8
    data[2]  = 0x81
    data[3]  = 1
    data[4]  = 1
    data[21] = 0x80
    let image = expect Image.decode("wide.wbmp", data)
    Swag.require(image.width == 129 and image.height == 1 and image.pixels[128] == 255)

    var rejected: Swag.Error
    discard catch Image.decode("wide.wbmp", data, {maxPixels: 128}) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    discard catch Image.decode("truncated.wbmp", data[0 until 21]) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
    const TooLarge: [8] u8 = [0, 0, 0x90, 0x80, 0x80, 0x80, 0, 1]
    discard catch Image.decode("overflow.wbmp", TooLarge) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

#test
{
    // White is a set bit, black is clear, and each row starts on a fresh byte boundary.
    var image = Image.create(9, 2, .Gray8)
    const Top:    [9] u8 = [0, 255, 0, 255, 0, 255, 0, 255, 0]
    const Bottom: [9] u8 = [255, 0, 255, 0, 255, 0, 255, 0, 255]
    for x in 9
    {
        image.pixels[x]     = Bottom[x]
        image.pixels[9 + x] = Top[x]
    }

    const Expected: [8] u8 = [0, 0, 9, 2, 0x55, 0, 0xAA, 0x80]
    let bytes = expect image.encodeToBytes("packed.wbmp")
    Swag.require(Slice.equals(bytes.toSlice(), Expected))
    let decoded = expect Image.decode("packed.wbmp", bytes.toSlice())
    Swag.require(Slice.equals(decoded.pixels.toSlice(), image.pixels.toSlice()))
}

#test
{
    // Tail bits stay clear for widths on either side of byte and multi-byte integer boundaries.
    const Widths: [9] s32 = [1, 7, 8, 9, 15, 16, 17, 129, 16_384]
    for width in Widths
    {
        var image = Image.create(width, 2, .Gray8)
        for i in image.pixels.count
        {
            image.pixels[i] = 255
        }

        let bytes      = expect image.encodeToBytes("padding.wbmp")
        let headerSize = width < 128 ? 4_u64 : width == 16_384 ? 6_u64 : 5_u64
        Swag.require(bytes[0] == 0 and bytes[1] == 0)
        if width < 128
        {
            Swag.require(bytes[2] == cast(u8, width) and bytes[3] == 2)
        }
        else if width == 16_384
        {
            Swag.require(bytes[2] == 0x81 and bytes[3] == 0x80 and bytes[4] == 0 and bytes[5] == 2)
        }
        else
        {
            Swag.require(bytes[2] == 0x81 and bytes[3] == cast(u8, width - 128) and bytes[4] == 2)
        }

        let rowBytes = cast(u64, (width + 7) / 8)
        Swag.require(bytes.count == headerSize + 2 * rowBytes)
        for y in 2
        {
            let row = bytes.storage() + headerSize + y * rowBytes
            for x in rowBytes
            {
                let expected = x + 1 == rowBytes and width % 8 != 0 ?
                               cast(u8, (0xFF << (8 - (width % 8))) & 0xFF) : 0xFF_u8
                Swag.require(row[x] == expected)
            }
        }
    }
}

#test
{
    let unsupported = Image.create(1, 1, .RGB8)
    var rejected: Swag.Error
    discard catch unsupported.encodeToBytes("unsupported.wbmp") into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)

    var invalid = Image.create(1, 1, .Gray8)
    invalid.pixels.free()
    discard catch invalid.encodeToBytes("invalid.wbmp") into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}
