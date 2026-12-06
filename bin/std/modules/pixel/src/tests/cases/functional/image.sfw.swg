#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func buildSfw(jpeg: [..] const u8, omitHuffman: bool)->Array!{u8}
{
    var result: Array!{u8}
    result.add(cast([..] const u8, "SFW94A"))
    result.add([0x42_u8, 0xFF, 0xC8, 0x00, 0xFF, 0x42, 0x12])
    const EmbeddedHeader: [20] u8 = [0xFF, 0xC8, 0xFF, 0xD0, 0, 16,
                                     'S', 'F', 'W', '9', '4', 0, 0, 0, 0, 1, 0, 1, 0, 0]
    result.add(EmbeddedHeader)

    var offset = 2_u64
    while offset < jpeg.count
    {
        Swag.require(jpeg[offset] == 0xFF)
        let marker      = jpeg[offset + 1]
        let length      = (cast(u64, jpeg[offset + 2]) << 8) | jpeg[offset + 3]
        let end         = offset + length + 2
        let writeOffset = result.count
        if marker != 0xE0 and (marker != 0xC4 or not omitHuffman)
        {
            result.add(jpeg[offset until end])
        }

        switch marker
        {
        case 0xE0:
            break

        case 0xDB:
            result[writeOffset + 1] = 0xCB

        case 0xC0:
            result[writeOffset + 1] = 0xA0

        case 0xC4:
            if not omitHuffman
            {
                result[writeOffset + 1] = 0xA4
            }

        case 0xDA:
            result[writeOffset + 1] = 0xCA
            Swag.require(jpeg[jpeg.count - 2] == 0xFF and jpeg[jpeg.count - 1] == 0xD9)
            result.add(jpeg[end until jpeg.count - 2])
            result.add([0xFF_u8, 0xC9])
            return #move result

        default:
            Swag.require(false)
        }

        offset = end
    }

    Swag.require(false)
    return #move result
}

#test
{
    var source = Image.create(17, 9, .RGB8)
    for i in source.pixels.count
    {
        source.pixels[i] = cast(u8, ((i * 37 + i / 51 * 19) & 255))
    }

    let jpeg     = expect source.encodeToBytes("image.jpg")
    var expected = expect Image.decode("encoded.jpg", jpeg.toSlice())
    expected.flip()
    for omitHuffman in [false, true]
    {
        var sfw = buildSfw(jpeg.toSlice(), omitHuffman)

        // SFW can carry thumbnails or metadata after the primary JPEG.
        sfw.add([0xFF_u8, 0xC8, 0xFF, 0xD0, 0, 0, 0xFF, 0xC9])
        let actual = expect Image.decode("image.SFW", sfw.toSlice())
        Swag.require(actual.width == 17 and actual.height == 9)
        Swag.require(actual.pixelFormat == expected.pixelFormat)
        Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))

        let probe = expect Image.decode("image.sfw", sfw.toSlice(), {decodePixels: false})
        Swag.require(probe.width == actual.width and probe.height == actual.height)
        Swag.require(probe.pixels.isEmpty())

        var reader = expect ImageReader.decode("photo.sfw", sfw.toSlice())
        Swag.require(reader.info.frames.count == 1)
        Swag.require(reader.info.frames[0].width == actual.width and reader.info.frames[0].height == actual.height)
        let frame = expect reader.read(0)
        Swag.require(Slice.equals(frame.pixels.toSlice(), expected.pixels.toSlice()))
    }
}

#test
{
    let source = Image.create(8, 8, .RGB8)
    let jpeg   = expect source.encodeToBytes("image.jpg")
    var sfw    = buildSfw(jpeg.toSlice(), true)
    var error: Swag.Error

    discard catch Image.decode("limited.sfw", sfw.toSlice(), {maxPixels: 63}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Image.decode("input-limit.sfw", sfw.toSlice(), {maxInputBytes: sfw.count - 1}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Image.decode("truncated.sfw", sfw.toSlice()[0 until sfw.count - 1]) into error
    Swag.require(error.value() is InvalidFormatError)
    discard catch Image.decode("truncated-probe.sfw", sfw.toSlice()[0 until sfw.count - 1], {decodePixels: false}) into error
    Swag.require(error.value() is InvalidFormatError)

    // The test prefix and SOI/APP0 markers occupy 17 bytes before the APP0 length.
    sfw[17] = 0xFF
    discard catch Image.decode("long-segment.sfw", sfw.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    var source = Image.create(9, 3, .RGB8)
    for i in source.pixels.count
    {
        source.pixels[i] = cast(u8, ((i * 13 + i / 27 * 37) & 255))
    }

    let jpeg      = expect source.encodeToBytes("image.jpg")
    let unindexed = buildSfw(jpeg.toSlice(), true)
    let expected  = expect Image.decode("compatibility.sfw", unindexed.toSlice())
    let embedded  = unindexed.toSlice()[13 to]
    const Header: [12] u8 = ['S', 'F', 'W', '9', '4', 'A', 4, 0, 1, 0, 2, 0]
    let imageBlock: [3] u32 = [Math.nativeToLittleEndian(0x07D0_u32),
                               Math.nativeToLittleEndian(32_u32),
                               Math.nativeToLittleEndian(cast(u32, embedded.count + 32))]
    var edge: [16] u8
    var sfw:  Array!{u8}
    sfw.add(Header)
    sfw.add(Swag.makeSlice(cast([*] const u8, imageBlock.buffer), #sizeof(#typeof(imageBlock))))

    // Unrelated data that looks like a JPEG does not override the indexed primary image.
    sfw.add([0xFF_u8, 0xC8, 0xFF, 0xD0, 0, 1, 0, 0])
    sfw.add(edge)
    sfw.add(embedded)
    sfw.add(edge)

    let actual = expect Image.decode("indexed.sfw", sfw.toSlice())
    Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
    let probe = expect Image.decode("indexed.sfw", sfw.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 9 and probe.height == 3 and probe.pixels.isEmpty())

    var error: Swag.Error
    discard catch Image.decode("truncated-indexed.sfw", sfw.toSlice()[0 until sfw.count - 1]) into error
    Swag.require(error.value() is InvalidFormatError)
}
